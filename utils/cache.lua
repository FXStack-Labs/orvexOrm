-- utils/cache.lua
--
-- Query result cache with TTL, bounded size (LRU eviction, in entries and in
-- approximate bytes) and a per-table index so a write only purges the
-- entries of the tables it touches.
-- Per-table generations let a read that yielded across a write refuse to
-- cache its pre-write rows (see `snapshot` / `setIfFresh`).

local Helpers = OrvexHelpers or require("utils.helpers")
local WrittenTables = OrvexSqlWrittenTables or require("utils.sql_written_tables")
local Profiler = OrvexProfiler or require("utils.profiler")

---@class OrvexCacheEntry
---@field key string
---@field value any
---@field expires number
---@field tables string[]
---@field bytes integer approximate size of `value` (see Cache.approxSize)
---@field prev OrvexCacheEntry
---@field next OrvexCacheEntry

---@class OrvexCacheSnapshot
---@field tables string[] tables the pending result depends on
---@field generations integer[] generation of each table, same order
---@field epoch integer cache epoch, bumped by every flush

---@class OrvexCache
---@field private _store table<string, OrvexCacheEntry>
---@field private _byTable table<string, table<string, true>>
---@field private _lru OrvexCacheEntry sentinel of the circular recency list
---@field private _count integer
---@field private _ttl number
---@field private _maxEntries integer
---@field private _maxRows integer
---@field private _maxBytes integer
---@field private _bytes integer approximate size of every cached value
---@field private _nextSweep number
---@field private _enabled boolean
---@field private _generations table<string, integer> bumped on each table invalidation
---@field private _epoch integer bumped on each flush or key invalidation
---@field private _dependents table<string, table<string, true>> tables a write on the key table may also change
local Cache = {}
Cache.__index = Cache

local DEFAULT_TTL         = 60
local DEFAULT_MAX_ENTRIES = 1000
local DEFAULT_MAX_ROWS    = 5000
--- Approximate bytes of cached values per cache instance (A-20).
local DEFAULT_MAX_BYTES   = 64 * 1024 * 1024

-- Approximate Lua 5.4 costs (64-bit): a table header, one array or hash
-- slot, a string header. Close enough to bound memory, not to account it.
local TABLE_BYTES  = 56
local SLOT_BYTES   = 32
local STRING_BYTES = 24

--- Index bucket for entries whose SQL names no recognisable table:
--- any table invalidation purges them, so they can never go stale.
local ANY_TABLE = "\0*"

local TABLE_KEYWORDS = { "from", "join", "into", "update" }

--- Keywords that may stand between FROM/JOIN and the table name (PostgreSQL
--- FROM ONLY t, JOIN LATERAL t): skipped by the table scan.
local TABLE_PREFIX_KEYWORDS = { "only", "lateral" }

--- A FROM name followed by a comma before any parenthesis: an implicit join
--- whose later tables the keyword scan cannot see. False positives only
--- over-invalidate: a GROUP BY or ORDER BY on several columns after a plain
--- FROM (`GROUP BY a, b`, a paginate sorted by a column then the key) is
--- purged by any write.
local FROM_NAME_PATTERN = "%f[%w_]from%s+[%w_$`\"%.]+()"
local LIST_DELIMITERS = "[,()]"

--- A comment right after FROM or JOIN (`FROM /* c */ t`, `-- c`, `# c`, in a raw
--- fragment): the keyword scan cannot see the table behind it.
local COMMENTED_TABLE_PATTERNS = {}
for _, clause in ipairs({ "from", "join" }) do
    for _, opener in ipairs({ "/%*", "%-%-", "#" }) do
        COMMENTED_TABLE_PATTERNS[#COMMENTED_TABLE_PATTERNS + 1] = "%f[%w_]" .. clause .. "%s*" .. opener
    end
end

local TYPE_TAGS = { string = "s", number = "n", boolean = "b" }

-- ─── Keys ──────────────────────────────────────────────────────────

--- Floats get their own tag and a round-trip exact text: `tostring`
--- keeps only 14 significant digits, so distinct floats would collide.
---@param value any
---@return string|nil tag nil when the value cannot be serialised
---@return string text
local function encodeParam(value)
    if math.type(value) == "float" then
        return "f", ("%.17g"):format(value)
    end
    return TYPE_TAGS[type(value)], tostring(value)
end

---@param sql string
---@param params any[]
---@return string|nil header nil when a parameter cannot be serialised
---@return string[] values
local function describeParams(sql, params)
    local header = { tostring(#sql) }
    local values = {}
    for i = 1, #params do
        local tag, text = encodeParam(params[i])
        if not tag then return nil, values end
        header[i + 1] = tag .. #text
        values[i] = text
    end
    return table.concat(header, ","), values
end

--- Builds a collision-free key: a header holding the optional `scope`
--- (the adapter's: one database's rows are never served to another), the
--- SQL length and the type and length of each parameter, then the readable
--- `sql:p1:p2` body. Returns nil when a parameter is a table, function or
--- userdata: such queries are not cacheable (their string form is an address).
---@param sql string
---@param params? any[]
---@param scope? string letters and digits only
---@return string|nil
function Cache.makeKey(sql, params, scope)
    local header, values = describeParams(sql, params or {})
    if not header then return nil end
    if scope ~= nil then
        Helpers.ensure(tostring(scope):match("^[%w]+$"),
            "[OrvexORM] Cache.makeKey: the scope must hold letters and digits only")
        header = scope .. "#" .. header
    end
    if #values == 0 then
        return header .. "|" .. sql
    end
    return header .. "|" .. sql .. ":" .. table.concat(values, ":")
end

-- ─── Approximate size ──────────────────────────────────────────────

local sizeOf

---@param value table
---@param seen table<table, true>
---@return integer
local function tableSize(value, seen)
    if seen[value] then return 0 end
    seen[value] = true
    local total = TABLE_BYTES
    for key, item in pairs(value) do
        total = total + SLOT_BYTES + sizeOf(key, seen) + sizeOf(item, seen)
    end
    return total
end

---@param value any
---@param seen table<table, true>
---@return integer
sizeOf = function(value, seen)
    local kind = type(value)
    if kind == "string" then return STRING_BYTES + #value end
    if kind == "table" then return tableSize(value, seen) end
    return 0 -- numbers, booleans and nil live in their slot
end

--- Approximate memory held by `value` (rows of a result): table headers,
--- slots and string bytes. Linear in the size of the value; a table met
--- twice (or a cycle) counts once.
---@param value any
---@return integer
function Cache.approxSize(value)
    return sizeOf(value, {})
end

-- ─── Table index ───────────────────────────────────────────────────

--- e.g. users, `users`, db.users, `db`.`users`, "public"."users" give users: the same
--- normalisation as the tables a raw write reports (utils/sql_written_tables.lua).
local bareTableName = WrittenTables.bareTableName

--- The SQL text of a key built by `makeKey` (its header starts with the SQL
--- length), so bound values never feed the table scan; any other key whole.
---@param key string
---@return string
local function sqlOfKey(key)
    local header, bodyStart = key:match("^([%w,#]*)|()")
    local length = header and (header:match("^%w+#(%d+)") or header:match("^(%d+)"))
    if not length then return key end
    return key:sub(bodyStart, bodyStart + tonumber(length) - 1)
end

--- True when some FROM name is followed by a comma before any parenthesis.
--- Linear: the next delimiter is searched once and reused by the following
--- FROMs that come before it.
---@param lowered string
---@return boolean
local function hasTableList(lowered)
    local delimiter, delimiterAt = nil, 0 ---@type string|nil, integer|false
    for nameEnd in lowered:gmatch(FROM_NAME_PATTERN) do
        if delimiterAt ~= false and delimiterAt < nameEnd then
            delimiterAt = lowered:find(LIST_DELIMITERS, nameEnd) or false
            delimiter = delimiterAt and lowered:sub(delimiterAt, delimiterAt)
        end
        if delimiter == "," then return true end
        if delimiterAt == false then return false end
    end
    return false
end

--- Most statements hold no comment: three plain searches for the openers then spare the
--- six pattern searches, which all need one of them.
---@param lowered string
---@return boolean
local function hasCommentedTable(lowered)
    if not (lowered:find("--", 1, true) or lowered:find("/*", 1, true) or lowered:find("#", 1, true)) then
        return false
    end
    for _, pattern in ipairs(COMMENTED_TABLE_PATTERNS) do
        if lowered:find(pattern) then return true end
    end
    return false
end

--- `sql` lowered, with ONLY / LATERAL removed after FROM and JOIN, and the
--- STRAIGHT_JOIN keyword spaced out, so the keyword scan sees the table name.
--- Only the whole keyword is spaced out: a table named `guild_join` keeps its name.
---@param sql string
---@return string
local function normalisedSql(sql)
    local lowered = sql:lower():gsub("%f[%w_]straight_join%f[^%w_]", "straight join")
    for _, clause in ipairs({ "from", "join" }) do
        for _, keyword in ipairs(TABLE_PREFIX_KEYWORDS) do
            lowered = lowered:gsub("%f[%w_]" .. clause .. "%s+" .. keyword .. "%f[^%w_]", clause)
        end
    end
    return lowered
end

---@param key string
---@return string[]
local function tablesReferencedBy(key)
    local lowered, found, tables = normalisedSql(sqlOfKey(key)), {}, {}
    for _, keyword in ipairs(TABLE_KEYWORDS) do
        for identifier in lowered:gmatch("%f[%w_]" .. keyword .. "%s+([%w_$`\"%.]+)") do
            local name = bareTableName(identifier)
            if name ~= "" and not found[name] then
                found[name] = true
                tables[#tables + 1] = name
            end
        end
    end
    if #tables == 0 or hasTableList(lowered) or hasCommentedTable(lowered) then
        tables[#tables + 1] = ANY_TABLE
    end
    return tables
end

---@param tables? string|string[]
---@return string[]|nil
local function normaliseTables(tables)
    if tables == nil then return nil end
    if type(tables) == "string" then tables = { tables } end
    local normalised = {}
    for i, name in ipairs(tables) do
        normalised[i] = bareTableName(name:lower())
    end
    return normalised
end

-- ─── Construction ──────────────────────────────────────────────────

--- `maxRows` bounds a single entry: a result with more rows is not cached.
--- `maxBytes` bounds the approximate size of all entries together: the least
--- recently used go first, and a result larger than the budget is not cached.
---@param opts? { ttl?: number, enabled?: boolean, maxEntries?: integer, maxRows?: integer, maxBytes?: integer, sweepInterval?: number }
---@return OrvexCache
function Cache.new(opts)
    opts = opts or {}
    local self = setmetatable({}, Cache)
    self._ttl           = opts.ttl or DEFAULT_TTL
    self._maxEntries    = opts.maxEntries or DEFAULT_MAX_ENTRIES
    self._maxRows       = opts.maxRows or DEFAULT_MAX_ROWS
    self._maxBytes      = opts.maxBytes or DEFAULT_MAX_BYTES
    Helpers.ensure(math.type(self._maxBytes) == "integer" and self._maxBytes > 0,
        "[OrvexORM] Cache.new: maxBytes must be a positive integer")
    Helpers.ensure(type(self._ttl) == "number", "[OrvexORM] Cache.new: ttl must be a number (seconds)")
    Helpers.ensure(type(self._maxEntries) == "number" and self._maxEntries >= 0,
        "[OrvexORM] Cache.new: maxEntries must be a number, 0 or more")
    Helpers.ensure(type(self._maxRows) == "number", "[OrvexORM] Cache.new: maxRows must be a number")
    Helpers.ensure(opts.sweepInterval == nil or type(opts.sweepInterval) == "number",
        "[OrvexORM] Cache.new: sweepInterval must be a number (seconds)")
    self._sweepInterval = opts.sweepInterval
    self._enabled       = opts.enabled ~= false
    self._hits          = 0
    self._misses        = 0
    self._generations   = {}
    self._epoch         = 0
    self._dependents    = {}
    self:_reset()
    return self
end

---@private
function Cache:_reset()
    local sentinel = {}
    sentinel.prev, sentinel.next = sentinel, sentinel
    self._store     = {}
    self._byTable   = {}
    self._lru       = sentinel
    self._count     = 0
    self._bytes     = 0
    self._nextSweep = 0
end

---@return boolean
function Cache:isEnabled()
    return self._enabled
end

-- ─── Recency list ──────────────────────────────────────────────────

local function unlink(entry)
    entry.prev.next = entry.next
    entry.next.prev = entry.prev
end

---@private
function Cache:_pushFront(entry)
    local head = self._lru
    entry.prev, entry.next = head, head.next
    head.next.prev = entry
    head.next = entry
end

---@private
---@return OrvexCacheEntry|nil
function Cache:_leastRecent()
    local tail = self._lru.prev
    if tail == self._lru then return nil end
    return tail
end

-- ─── Entry bookkeeping ─────────────────────────────────────────────

---@private
function Cache:_index(entry)
    for _, name in ipairs(entry.tables) do
        local bucket = self._byTable[name]
        if not bucket then
            bucket = {}
            self._byTable[name] = bucket
        end
        bucket[entry.key] = true
    end
end

---@private
function Cache:_unindex(entry)
    for _, name in ipairs(entry.tables) do
        local bucket = self._byTable[name]
        if bucket then
            bucket[entry.key] = nil
            if next(bucket) == nil then self._byTable[name] = nil end
        end
    end
end

---@private
---@param key string
function Cache:_remove(key)
    local entry = self._store[key]
    if not entry then return end
    self._store[key] = nil
    unlink(entry)
    self:_unindex(entry)
    self._count = self._count - 1
    self._bytes = self._bytes - entry.bytes
end

---@private
---@param keys table<string, true>|nil
function Cache:_removeAll(keys)
    if not keys then return end
    local toRemove = {}
    for key in pairs(keys) do
        toRemove[#toRemove + 1] = key
    end
    for _, key in ipairs(toRemove) do
        self:_remove(key)
    end
end

---@private
function Cache:_evictOverflow()
    while self._count > self._maxEntries or self._bytes > self._maxBytes do
        self:_remove(self:_leastRecent().key)
    end
end

---@private
---@param now number
function Cache:_sweepIfDue(now)
    if now < self._nextSweep then return end
    self:purgeExpired()
    self._nextSweep = now + math.max(1, self._sweepInterval or self._ttl)
end

-- ─── Generations ──────────────────────────────────────────────────

---@private
---@param name string normalised table name
---@return integer
function Cache:_generation(name)
    return self._generations[name] or 0
end

---@private
---@param name string normalised table name
function Cache:_bumpGeneration(name)
    self._generations[name] = self:_generation(name) + 1
end

---@private
---@param token OrvexCacheSnapshot
---@return boolean
function Cache:_isFresh(token)
    if token.epoch ~= self._epoch then return false end
    for i, name in ipairs(token.tables) do
        if self:_generation(name) ~= token.generations[i] then return false end
    end
    return true
end

-- ─── Public API ────────────────────────────────────────────────────

---@param key string|nil nil (uncacheable query) always misses silently
---@return any|nil value
---@return boolean hit
function Cache:get(key)
    if not self._enabled or key == nil then
        return nil, false
    end

    local entry = self._store[key]
    if not entry then
        self._misses = self._misses + 1
        return nil, false
    end

    if os.time() >= entry.expires then
        self:_remove(key)
        self._misses = self._misses + 1
        return nil, false
    end

    unlink(entry)
    self:_pushFront(entry)
    self._hits = self._hits + 1
    return entry.value, true
end

--- Tables are detected from the FROM/JOIN/INTO/UPDATE clauses of the key's
--- SQL (never its bound values) when `tables` is omitted. A result over the `maxRows` or `maxBytes`
--- budget is not cached, and drops any previous entry for the key.
---@param key string|nil nil (uncacheable query) is ignored
---@param value any
---@param ttl? number
---@param tables? string|string[] tables the cached result depends on
function Cache:set(key, value, ttl, tables)
    if not self._enabled or key == nil then return end

    local now = os.time()
    self:_sweepIfDue(now)
    self:_remove(key)
    if type(value) == "table" and #value > self._maxRows then return end
    local bytes = Cache.approxSize(value)
    if bytes > self._maxBytes then return end

    local entry = {
        key     = key,
        value   = value,
        expires = now + (ttl or self._ttl),
        tables  = normaliseTables(tables) or tablesReferencedBy(key),
        bytes   = bytes,
    }
    self._store[key] = entry
    self:_pushFront(entry)
    self:_index(entry)
    self._count = self._count + 1
    self._bytes = self._bytes + bytes
    self:_evictOverflow()
end

--- Captures the state of the tables `key` depends on, before running the
--- query whose result `setIfFresh` will store. Tables are detected from
--- the key when `tables` is omitted, as in `set`.
---@param key string
---@param tables? string|string[] tables the result will depend on
---@return OrvexCacheSnapshot
function Cache:snapshot(key, tables)
    local names = normaliseTables(tables) or tablesReferencedBy(key)
    local generations = {}
    for i, name in ipairs(names) do
        generations[i] = self:_generation(name)
    end
    return { tables = names, generations = generations, epoch = self._epoch }
end

--- `set`, unless a table of the snapshot was invalidated (or the cache
--- flushed) since `snapshot`: the result may predate that write, so it
--- is dropped rather than served until its TTL expires.
---@param key string|nil nil (uncacheable query) is ignored
---@param value any
---@param token OrvexCacheSnapshot returned by `snapshot` for this key
---@param ttl? number
---@return boolean stored false when the snapshot went stale or the cache is off
function Cache:setIfFresh(key, value, token, ttl)
    Helpers.ensure(type(token) == "table" and type(token.tables) == "table",
        "[OrvexORM] Cache:setIfFresh: the token must come from Cache:snapshot")
    if not self._enabled or key == nil or not self:_isFresh(token) then
        return false
    end
    self:set(key, value, ttl, token.tables)
    return self._store[key] ~= nil
end

---@param key string
function Cache:invalidate(key)
    self._epoch = self._epoch + 1
    self:_remove(key)
end

---@param prefix string
function Cache:invalidatePrefix(prefix)
    self._epoch = self._epoch + 1
    local matching = {}
    for key in pairs(self._store) do
        if key:sub(1, #prefix) == prefix then
            matching[key] = true
        end
    end
    self:_removeAll(matching)
end

--- Records that a write on `parent` may also change `child` (a foreign key
--- ON DELETE/UPDATE CASCADE or SET NULL, a trigger): invalidating `parent`
--- then invalidates `child` too. Kept across flushes.
---@param parent string
---@param child string
function Cache:addDependent(parent, child)
    local parentName, childName = bareTableName(parent:lower()), bareTableName(child:lower())
    if parentName == childName then return end
    local children = self._dependents[parentName]
    if not children then
        children = {}
        self._dependents[parentName] = children
    end
    children[childName] = true
end

---@private
---@param name string normalised table name
---@param seen table<string, true>
function Cache:_invalidateWithDependents(name, seen)
    if seen[name] then return end
    seen[name] = true
    self:_bumpGeneration(name)
    self:_removeAll(self._byTable[name])
    for child in pairs(self._dependents[name] or {}) do self:_invalidateWithDependents(child, seen) end
end

--- Purges entries reading `tableName` (exact name, JOINs and subqueries
--- included), entries of the tables that depend on it (`addDependent`) and
--- entries whose tables are unknown. A quoted or schema-qualified name
--- matches its bare table, like the index.
---@param tableName string e.g. users, `users`, db.users, `db`.`users`
function Cache:invalidateTable(tableName)
    self:_invalidateWithDependents(bareTableName(tableName:lower()), {})
    self:_bumpGeneration(ANY_TABLE)
    self:_removeAll(self._byTable[ANY_TABLE])
end

--- Removes every expired entry.
---@return integer removed
function Cache:purgeExpired()
    local now, expired, removed = os.time(), {}, 0
    for key, entry in pairs(self._store) do
        if now >= entry.expires then
            expired[key] = true
            removed = removed + 1
        end
    end
    self:_removeAll(expired)
    return removed
end

function Cache:flush()
    self._epoch = self._epoch + 1
    self:_reset()
end

---@param enabled boolean
function Cache:setEnabled(enabled)
    self._enabled = enabled
    if not enabled then
        self:flush()
    end
end

---@return { hits: integer, misses: integer, hitRate: number, entries: integer, maxEntries: integer, bytes: integer, maxBytes: integer }
function Cache:stats()
    local total = self._hits + self._misses
    return {
        hits       = self._hits,
        misses     = self._misses,
        hitRate    = total > 0 and (self._hits / total) or 0,
        entries    = self:size(),
        maxEntries = self._maxEntries,
        bytes      = self._bytes,
        maxBytes   = self._maxBytes,
    }
end

---@return integer
function Cache:size()
    return self._count
end

Cache.DEFAULT_MAX_BYTES = DEFAULT_MAX_BYTES

-- The costly parts (key building, table detection and size of a stored result,
-- invalidation) never yield: they show as orvexorm:cache in a profile.
Cache.makeKey = Profiler.wrap(Profiler.CACHE, Cache.makeKey)
Cache.set = Profiler.wrap(Profiler.CACHE, Cache.set)
Cache.snapshot = Profiler.wrap(Profiler.CACHE, Cache.snapshot)
Cache.invalidateTable = Profiler.wrap(Profiler.CACHE, Cache.invalidateTable)

OrvexCache = Cache
return Cache
