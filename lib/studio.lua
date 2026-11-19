-- lib/studio.lua
-- OrvexORM Studio — web database browser, 100% Lua, zero dependencies.
-- Uses FiveM's built-in HTTP handler + oxmysql for queries.
-- Commands: orvexstudio / orvexstudio stop
-- The Studio is served by the resource HTTP handler, so it listens on the server port.

local studioActive = false
local studioToken = nil
local studioTokenExpiresAt = 0
local Errors = OrvexErrors or require("utils.errors")
local Logger = OrvexLogger or require("utils.logger")
local Helpers = OrvexHelpers or require("utils.helpers")

-- ─── Brute-force protection ─────────────────────────────────────────

local MAX_FAILED_ATTEMPTS = 5
local LOCKOUT_SECONDS = 300
local TOKEN_LIFETIME_SECONDS = 1800
local MAX_BODY_BYTES = 1024 * 1024
local REQUEST_WINDOW_SECONDS = 60
local MAX_REQUESTS_PER_WINDOW = 120
-- A query-string token is a guess no lockout counts (a cross-site page can
-- send one), so it gets its own, looser per-window budget.
local MAX_QUERY_TOKEN_FAILURES_PER_WINDOW = 20

local MAX_TRACKED_ADDRESSES = 2048

local DEFAULT_PAGE_SIZE = 25
local MAX_PAGE_SIZE = 100
local MAX_FILTER_VALUE_LENGTH = 512

-- Both stores are keyed on the client host taken from req.address. FXServer
-- reports the TCP peer, so behind a same-host reverse proxy every client
-- shares 127.0.0.1: one lockout or rate window then applies to everyone.

---@type table<string, { count: integer, lockedUntil: number, lastFailureAt: number, lockoutReported: boolean|nil }>
local failedAttempts = {}
---@type table<string, { startedAt: number, count: integer }>
local requestWindows = {}
---@type table<string, { startedAt: number, count: integer }>
local queryTokenFailures = {}

-- An eviction policy tells a bounded store which entries are dead and,
-- among live ones, which to drop first: active limits are dropped last.
local FAILED_ATTEMPTS_POLICY = {
    isExpired = function(entry, now) return entry.lockedUntil > 0 and now >= entry.lockedUntil end,
    evictionRank = function(entry, now)
        if entry.lockedUntil > now then return math.huge, entry.lockedUntil end
        return 0, entry.lastFailureAt
    end,
}

local function isWindowOver(window, now) return now - window.startedAt >= REQUEST_WINDOW_SECONDS end

---@param limit integer windows past this count are dropped last
local function windowPolicy(limit)
    return {
        isExpired = isWindowOver,
        evictionRank = function(window)
            if window.count > limit then return math.huge, window.startedAt end
            return 0, window.startedAt
        end,
    }
end

local REQUEST_WINDOWS_POLICY = windowPolicy(MAX_REQUESTS_PER_WINDOW)
local QUERY_TOKEN_FAILURES_POLICY = windowPolicy(MAX_QUERY_TOKEN_FAILURES_PER_WINDOW - 1)

local function countEntries(store)
    local count = 0
    for _ in pairs(store) do count = count + 1 end
    return count
end

local function pruneExpired(store, policy, now)
    for key, entry in pairs(store) do
        if policy.isExpired(entry, now) then store[key] = nil end
    end
end

local function evictLowestRanked(store, policy, now)
    local victim, victimTier, victimAge
    for key, entry in pairs(store) do
        local tier, age = policy.evictionRank(entry, now)
        if not victim or tier < victimTier or (tier == victimTier and age < victimAge) then
            victim, victimTier, victimAge = key, tier, age
        end
    end
    if victim then store[victim] = nil end
end

-- Keeps a store under MAX_TRACKED_ADDRESSES without ever clearing it
-- wholesale: expired entries go first, then the oldest inactive one, and an
-- active lockout or exceeded window only when nothing else is left.
local function boundedSet(store, policy, key, value)
    if store[key] == nil and countEntries(store) >= MAX_TRACKED_ADDRESSES then
        local now = os.time()
        pruneExpired(store, policy, now)
        if countEntries(store) >= MAX_TRACKED_ADDRESSES then evictLowestRanked(store, policy, now) end
    end
    store[key] = value
end

---@param address string
---@return boolean
local function isLockedOut(address)
    local entry = failedAttempts[address]
    if not entry then return false end
    if entry.lockedUntil > 0 and os.time() < entry.lockedUntil then
        return true
    end
    if entry.lockedUntil > 0 then
        failedAttempts[address] = nil
    end
    return false
end

---@param address string
local function registerFailure(address)
    local entry = failedAttempts[address] or { count = 0, lockedUntil = 0 }
    entry.count = entry.count + 1
    entry.lastFailureAt = os.time()
    if entry.count >= MAX_FAILED_ATTEMPTS then
        entry.lockedUntil = os.time() + LOCKOUT_SECONDS
        print(("^1[OrvexORM Studio] %s locked out after %d failed token attempts.^0"):format(address, entry.count))
    end
    boundedSet(failedAttempts, FAILED_ATTEMPTS_POLICY, address, entry)
end

-- ─── Token generation ──────────────────────────────────────────────

local MIN_TOKEN_LENGTH = 32
local MIN_TOKEN_DISTINCT_CHARACTERS = 10
local MIN_TOKEN_ENTROPY_BITS = 128
local WEAK_TOKEN_MESSAGE = "orvex_studio_token is too weak: use at least 32 random characters "
    .. "(128 bits or more). Generate one with: openssl rand -hex 32"

local function distinctCharacterCount(text)
    local seen, count = {}, 0
    for character in text:gmatch(".") do
        if not seen[character] then
            seen[character] = true
            count = count + 1
        end
    end
    return count
end

-- A token is periodic when it repeats its own prefix of length k (k at most
-- half its length), a trailing partial copy included: "0123456789" x 4.
local function isPeriodic(token)
    for period = 1, #token // 2 do
        if token:sub(period + 1) == token:sub(1, #token - period) then return true end
    end
    return false
end

-- Upper bound of the entropy a token can carry: length * log2(alphabet used).
-- It rejects short, periodic or tiny-alphabet tokens; `openssl rand -hex 32`
-- (64 hex chars, ~256 bits) and `openssl rand -base64 32` pass comfortably.
local function isStrongToken(token)
    if #token < MIN_TOKEN_LENGTH or isPeriodic(token) then return false end
    local distinct = distinctCharacterCount(token)
    if distinct < MIN_TOKEN_DISTINCT_CHARACTERS then return false end
    return #token * math.log(distinct, 2) >= MIN_TOKEN_ENTROPY_BITS
end

---@return string|nil token the configured token, nil when none is configured
---@return string|nil err set when a token is configured but too weak
local function configuredToken()
    if type(GetConvar) ~= "function" then return nil end
    local token = GetConvar("orvex_studio_token", "")
    if token == "" then return nil end
    if not isStrongToken(token) then return nil, WEAK_TOKEN_MESSAGE end
    return token
end

local function toHex(bytes)
    return (bytes:gsub(".", function(byte) return ("%02x"):format(byte:byte()) end))
end

---@param byteCount integer
---@return string|nil hex nil when the system random source is unavailable
local function secureRandomHex(byteCount)
    local source = io.open("/dev/urandom", "rb")
    if not source then return nil end
    local bytes = source:read(byteCount)
    source:close()
    if not bytes or #bytes ~= byteCount then return nil end
    return toHex(bytes)
end

local function generateToken()
    local provided, weakTokenError = configuredToken()
    if weakTokenError then return nil, weakTokenError end
    if provided then return provided end

    local token = secureRandomHex(32)
    if not token then
        return nil, "Secure randomness is unavailable. Set orvex_studio_token to a random token "
            .. "(generate one with: openssl rand -hex 32)."
    end
    return token
end

local NONCE_FALLBACK_WARNING = "No /dev/urandom on this host: the CSP nonce is weaker on this host "
    .. "(math.random seeded from the clock and the token). The page has no HTML injection sink for "
    .. "database values, so the nonce is defense-in-depth only. The token itself stays secure."

local function hasSecureRandom()
    local source = io.open("/dev/urandom", "rb")
    if not source then return false end
    source:close()
    return true
end

local function foldBytes(text)
    local folded = 0
    for index = 1, #text do folded = (folded * 31 + text:byte(index)) % 0x7FFFFFFF end
    return folded
end

-- Hosts without /dev/urandom (Windows) get a math.random nonce, seeded once
-- per activation. Acceptable only for the nonce: the token never falls back.
local function prepareNonceSource(token)
    if hasSecureRandom() then return end
    math.randomseed(os.time() ~ math.floor(os.clock() * 1000000) ~ foldBytes(token))
    print("^3[OrvexORM Studio] " .. NONCE_FALLBACK_WARNING .. "^0")
end

local function weakRandomHex(byteCount)
    local bytes = {}
    for index = 1, byteCount do bytes[index] = string.char(math.random(0, 255)) end
    return toHex(table.concat(bytes))
end

---@return string nonce
local function generateNonce()
    return secureRandomHex(16) or weakRandomHex(16)
end

local function constantTimeEquals(left, right)
    if type(left) ~= "string" or type(right) ~= "string" then return false end
    local difference = #left ~ #right
    local length = math.max(#left, #right)
    for index = 1, length do
        difference = difference | ((left:byte(index) or 0) ~ (right:byte(index) or 0))
    end
    return difference == 0
end

---@return integer count the events recorded for `address` in its current window, this one included
local function countInWindow(store, policy, address)
    local now = os.time()
    local window = store[address]
    if not window or isWindowOver(window, now) then
        boundedSet(store, policy, address, { startedAt = now, count = 1 })
        return 1
    end
    window.count = window.count + 1
    return window.count
end

---@param address string
---@return boolean exceeded
---@return boolean firstRejection true only for the first rejection of the window, so it is logged once
local function exceedsRequestLimit(address)
    local count = countInWindow(requestWindows, REQUEST_WINDOWS_POLICY, address)
    return count > MAX_REQUESTS_PER_WINDOW, count == MAX_REQUESTS_PER_WINDOW + 1
end

---@param address string
local function isQueryTokenThrottled(address)
    local window = queryTokenFailures[address]
    return window ~= nil and not isWindowOver(window, os.time())
        and window.count >= MAX_QUERY_TOKEN_FAILURES_PER_WINDOW
end

---@param address string
local function registerQueryTokenFailure(address)
    local count = countInWindow(queryTokenFailures, QUERY_TOKEN_FAILURES_POLICY, address)
    if count == MAX_QUERY_TOKEN_FAILURES_PER_WINDOW then
        Logger.warn("Studio request rejected", {
            errorCode = "RATE_LIMITED",
            technicalMessage = "Studio query-string token attempts throttled",
            address = address,
        })
    end
end

---@param address string
---@return boolean firstRejection true the first time a locked-out address is rejected
local function claimLockoutReport(address)
    local entry = failedAttempts[address]
    if not entry or entry.lockoutReported then return false end
    entry.lockoutReported = true
    return true
end

-- ─── Network allowlist ─────────────────────────────────────────────
-- Convar orvex_studio_allow: addresses or IPv4 CIDR ranges separated by
-- commas or spaces, "*" for any address. Loopback only by default.
-- Matched against req.address, the TCP peer: behind a same-host reverse
-- proxy every client is 127.0.0.1, so the default admits the whole proxy.

local DEFAULT_ALLOWED_ADDRESSES = "127.0.0.1, ::1"

---@type { any: boolean|nil, exact: string|nil, network: integer|nil, mask: integer|nil }[]
local allowedAddresses = {}

---@param address string|nil "ip:port", "[ipv6]:port", "::ffff:ipv4:port" or a bare IP
---@return string host lower-case host without port, IPv4-mapped prefix removed
local function hostFromAddress(address)
    if type(address) ~= "string" or address == "" then return "unknown" end
    local host = address:match("^%[(.-)%]")
        or address:match("^(.*%d+%.%d+%.%d+%.%d+):%d+$")
        or address
    return (host:lower():gsub("^::ffff:", ""))
end

---@return integer|nil
local function ipv4ToInteger(text)
    local a, b, c, d = text:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
    if not a then return nil end
    local value = 0
    for _, octet in ipairs({ tonumber(a), tonumber(b), tonumber(c), tonumber(d) }) do
        if octet > 255 then return nil end
        value = value * 256 + octet
    end
    return value
end

local function parseAllowEntry(entry)
    if entry == "*" then return { any = true } end
    local base, bits = entry:match("^([%d%.]+)/(%d+)$")
    if base then
        local network, prefix = ipv4ToInteger(base), tonumber(bits)
        if not network or prefix > 32 then return nil end
        local mask = prefix == 0 and 0 or ((0xFFFFFFFF << (32 - prefix)) & 0xFFFFFFFF)
        return { network = network & mask, mask = mask }
    end
    if entry:match("^[%x%.:]+$") then return { exact = hostFromAddress(entry) } end
    return nil
end

local function loadAllowList()
    local spec = type(GetConvar) == "function" and GetConvar("orvex_studio_allow", DEFAULT_ALLOWED_ADDRESSES) or DEFAULT_ALLOWED_ADDRESSES
    if spec:match("^%s*$") then spec = DEFAULT_ALLOWED_ADDRESSES end
    local entries, labels = {}, {}
    for token in spec:gmatch("[^,%s]+") do
        local entry = parseAllowEntry(token)
        if entry then
            entries[#entries + 1] = entry
            labels[#labels + 1] = token
        else
            print(("^1[OrvexORM Studio] Ignoring invalid orvex_studio_allow entry: %s^0"):format(token))
        end
    end
    return entries, table.concat(labels, ", ")
end

local function allowEntryMatches(entry, host)
    if entry.any then return true end
    if entry.exact then return entry.exact == host end
    local value = ipv4ToInteger(host)
    return value ~= nil and (value & entry.mask) == entry.network
end

---@param host string
local function isAddressAllowed(host)
    for _, entry in ipairs(allowedAddresses) do
        if allowEntryMatches(entry, host) then return true end
    end
    return false
end

-- ─── Host and Fetch Metadata checks ────────────────────────────────
-- A DNS-rebound page reaches the Studio under its own host name, so the
-- Host header must be localhost, an IP literal (a rebinding attack needs a
-- name) or a name from the convar orvex_studio_host. A request a browser
-- marks cross-site is refused too. Both are dropped before any counting,
-- so a hostile page cannot fill the rate limit or the lockout.

---@type table<string, boolean>
local allowedHostNames = {}

local function loadAllowedHostNames()
    local spec = type(GetConvar) == "function" and GetConvar("orvex_studio_host", "") or ""
    local names = {}
    for name in spec:gmatch("[^,%s]+") do names[name:lower()] = true end
    return names
end

---@param header string|nil the Host header, with or without a port
---@return string|nil host lower-case host name or IP literal, nil when malformed
local function hostFromHeader(header)
    if type(header) ~= "string" then return nil end
    local value = header:lower()
    return value:match("^%[([%x:%.]+)%]:?%d*$") or value:match("^([^:%[%]]+):?%d*$")
end

local function isHostAllowed(host)
    if not host then return false end
    return host == "localhost" or ipv4ToInteger(host) ~= nil or host:find(":", 1, true) ~= nil
        or allowedHostNames[host] == true
end

-- ─── JSON encoder (minimal, for API responses) ────────────────────

local JSON_SHORT_ESCAPES = {
    ['"'] = '\\"', ["\\"] = "\\\\", ["\b"] = "\\b", ["\f"] = "\\f",
    ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t",
}

local function escapeJsonChar(char)
    return JSON_SHORT_ESCAPES[char] or ("\\u%04x"):format(char:byte())
end

local function encodeString(value)
    return '"' .. value:gsub('[%c"\\]', escapeJsonChar) .. '"'
end

-- JSON has no NaN/Infinity: emit null so the browser can still parse the page.
local function encodeNumber(value)
    if value ~= value or value == math.huge or value == -math.huge then return "null" end
    return tostring(value)
end

local function isArray(value)
    if next(value) == nil then return true end
    if #value == 0 then return false end
    local maxIndex = 0
    for key in pairs(value) do
        if math.type(key) ~= "integer" or key < 1 then return false end
        if key > maxIndex then maxIndex = key end
    end
    return maxIndex == #value
end

local jsonEncode

local function encodeTable(value)
    local parts = {}
    if isArray(value) then
        for index, item in ipairs(value) do parts[index] = jsonEncode(item) end
        return "[" .. table.concat(parts, ",") .. "]"
    end
    for key, item in pairs(value) do
        parts[#parts + 1] = encodeString(tostring(key)) .. ":" .. jsonEncode(item)
    end
    return "{" .. table.concat(parts, ",") .. "}"
end

jsonEncode = function(val)
    local kind = type(val)
    if kind == "nil" then return "null" end
    if kind == "boolean" then return val and "true" or "false" end
    if kind == "number" then return encodeNumber(val) end
    if kind == "string" then return encodeString(val) end
    if kind == "table" then return encodeTable(val) end
    return encodeString(tostring(val))
end

-- ─── JSON decoder (minimal, for POST body) ─────────────────────────

local function jsonDecode(str)
    if not str or str == "" then return nil end
    -- Use FiveM's json global if available
    if json and json.decode then
        local ok, result = pcall(json.decode, str)
        if ok then return result end
    end
    return nil
end

-- ─── SQL safe identifier ───────────────────────────────────────────

local function safeName(name)
    if type(name) ~= "string" or not name:match("^[%w_]+$") then return nil end
    return "`" .. name .. "`"
end

-- ─── DB query helpers ───────────────────────────────────────────────
-- Routed through the ORM adapter, so the Studio works with both
-- oxmysql and mysql-async (same auto-detection as the ORM itself).

local function dbCall(operation, sql, params)
    local ok, result = pcall(operation, sql, params or {})
    if ok then return result end
    error(Errors.new("INTERNAL_ERROR", tostring(result)))
end

local function dbQuery(sql, params)
    return dbCall(OrvexORM.raw, sql, params)
end

local function dbFirstRow(sql, params)
    local result = dbQuery(sql, params)
    if type(result) == "table" and result[1] then return result[1] end
    return result
end

local function dbExecute(sql, params)
    return dbCall(OrvexORM.rawExec, sql, params)
end

-- ─── Request validation ────────────────────────────────────────────

local function validationError(message)
    error(Errors.new("VALIDATION_ERROR", message))
end

local function requireTableName(tableName)
    local tn = safeName(tableName)
    if not tn then validationError("Invalid table name") end
    return tn
end

local function requireColumnName(name)
    local column = safeName(name)
    if not column then validationError(string.format("Unsupported column name: %s", tostring(name))) end
    return column
end

-- Only JSON scalars are bound: a table would let the driver expand it
-- into `key` = value pairs or a list. JSON null decodes to nil, so NULL
-- is written through the explicit `nulls` list instead.
local function requireScalar(value, label)
    if not Helpers.isBindable(value) then
        validationError(label .. " must be a string, number or boolean")
    end
end

local function requireObject(value, message)
    if type(value) ~= "table" or (next(value) ~= nil and isArray(value)) then validationError(message) end
end

local function sortedKeys(map)
    local keys = {}
    for key in pairs(map) do keys[#keys + 1] = key end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    return keys
end

-- ─── API handlers ──────────────────────────────────────────────────

local function apiTables()
    local rows = dbQuery("SHOW TABLES")
    local tables = {}
    for _, row in ipairs(rows) do
        for _, v in pairs(row) do
            tables[#tables + 1] = v
            break
        end
    end
    return { tables = tables }
end

local function apiSchema(tableName)
    local rows = dbQuery("DESCRIBE " .. requireTableName(tableName))
    if type(rows) ~= "table" or #rows == 0 then error(Errors.new("NOT_FOUND", "Table not found")) end
    return { schema = rows }
end

local function apiCount(tableName)
    local row = dbFirstRow("SELECT COUNT(*) as cnt FROM " .. requireTableName(tableName))
    local cnt = row and (row.cnt or row["COUNT(*)"]) or 0
    return { count = tonumber(cnt) or 0 }
end

local FILTER_OPERATORS = {
    ["="] = true, ["!="] = true, [">"] = true, ["<"] = true, [">="] = true, ["<="] = true, ["LIKE"] = true,
}
local NULL_FILTER_OPERATORS = { ["IS NULL"] = true, ["IS NOT NULL"] = true }

---@return string clause the ORDER BY clause, or "" when no sort is requested
local function buildOrder(params)
    if not params.sort then return "" end
    local column = requireColumnName(params.sort)
    return " ORDER BY " .. column .. " " .. (params.dir == "desc" and "DESC" or "ASC")
end

---@return string clause the WHERE clause, or "" when no filter is requested
---@return any[] params the bound filter value, if any
local function buildFilter(params)
    if not params.filter_col then return "", {} end
    local column = requireColumnName(params.filter_col)
    local op = params.filter_op
    if NULL_FILTER_OPERATORS[op] then return " WHERE " .. column .. " " .. op, {} end
    if not FILTER_OPERATORS[op] then validationError("Unsupported filter operator") end
    local value = params.filter_val or ""
    if #value > MAX_FILTER_VALUE_LENGTH then validationError("Filter value is too long") end
    return " WHERE " .. column .. " " .. op .. " ?", { op == "LIKE" and ("%" .. value .. "%") or value }
end

---@return integer page
---@return integer perPage
local function parsePagination(params)
    local page = tonumber(params.page) or 1
    local perPage = tonumber(params.perPage) or DEFAULT_PAGE_SIZE
    if page < 1 or page % 1 ~= 0 then validationError("Page must be a positive integer") end
    if perPage < 1 or perPage % 1 ~= 0 then validationError("Page size must be a positive integer") end
    return page, math.min(MAX_PAGE_SIZE, perPage)
end

local function apiRows(tableName, params)
    local tn = requireTableName(tableName)
    local page, perPage = parsePagination(params)
    local orderClause = buildOrder(params)
    local whereClause, whereParams = buildFilter(params)

    local selectParams = { table.unpack(whereParams) }
    selectParams[#selectParams + 1] = perPage
    selectParams[#selectParams + 1] = (page - 1) * perPage
    local rows = dbQuery("SELECT * FROM " .. tn .. whereClause .. orderClause .. " LIMIT ? OFFSET ?", selectParams)

    local countRow = dbFirstRow("SELECT COUNT(*) as cnt FROM " .. tn .. whereClause, whereParams)
    local total = countRow and (tonumber(countRow.cnt) or tonumber(countRow["COUNT(*)"])) or 0

    return { rows = rows, total = total, page = page, perPage = perPage }
end

---@class StudioColumnWrite
---@field columns string[] quoted column names
---@field values any[] bound values, one per entry of `columns` that is not NULL
---@field isNull boolean[] true where the column is written as NULL

-- Reads `data` (column -> scalar) and `nulls` (list of column names) into
-- one ordered list of columns; NULL columns are written literally, unbound.
---@return StudioColumnWrite
local function columnWrites(data, nulls)
    requireObject(data, "Row data must be an object of columns")
    if nulls ~= nil and (type(nulls) ~= "table" or not isArray(nulls)) then
        validationError("nulls must be a list of column names")
    end
    local write = { columns = {}, values = {}, isNull = {} }
    for _, name in ipairs(sortedKeys(data)) do
        requireScalar(data[name], "Column values")
        write.columns[#write.columns + 1] = requireColumnName(name)
        write.isNull[#write.columns] = false
        write.values[#write.values + 1] = data[name]
    end
    for _, name in ipairs(nulls or {}) do
        if data[name] ~= nil then validationError("A column cannot be both set and NULL") end
        write.columns[#write.columns + 1] = requireColumnName(name)
        write.isNull[#write.columns] = true
    end
    if #write.columns == 0 then validationError("No valid columns") end
    return write
end

-- `pk` is either a column name with `pkValue`, or an object of every
-- primary key column -> value for a composite key.
---@return string clause "`a` = ? AND `b` = ?"
---@return any[] values
local function primaryKeyMatch(body)
    local pk = body.pk
    if type(pk) == "string" then pk = { [pk] = body.pkValue } end
    requireObject(pk, "Invalid primary key")
    if next(pk) == nil then validationError("Missing primary key value") end
    local conditions, values = {}, {}
    for _, name in ipairs(sortedKeys(pk)) do
        local column = safeName(name)
        if not column then validationError("Invalid primary key") end
        requireScalar(pk[name], "The primary key value")
        conditions[#conditions + 1] = column .. " = ?"
        values[#values + 1] = pk[name]
    end
    return table.concat(conditions, " AND "), values
end

local function appendAll(target, source)
    for _, value in ipairs(source) do target[#target + 1] = value end
    return target
end

local function rowNotFound()
    error(Errors.new("NOT_FOUND", "No row matches the primary key"))
end

local function rowExists(tn, whereClause, keyValues)
    local rows = dbQuery("SELECT 1 FROM " .. tn .. " WHERE " .. whereClause .. " LIMIT 1", keyValues)
    return type(rows) == "table" and rows[1] ~= nil
end

-- The insert body is either the row itself, or { data = row, nulls = {...} }.
-- A legacy row cannot hold a table value, so a table `data` is unambiguous.
local function insertPayload(body)
    if type(body.data) == "table" then return body.data, body.nulls end
    return body, nil
end

local function apiInsert(tableName, body)
    local tn = requireTableName(tableName)
    if type(body) ~= "table" then validationError("Missing JSON body") end

    local write = columnWrites(insertPayload(body))
    local placeholders = {}
    for index = 1, #write.columns do placeholders[index] = write.isNull[index] and "NULL" or "?" end

    local sql = "INSERT INTO " .. tn .. " (" .. table.concat(write.columns, ", ") .. ") VALUES (" .. table.concat(placeholders, ", ") .. ")"
    local id = dbExecute(sql, write.values)
    return { success = true, insertId = id }
end

local function apiUpdate(tableName, body)
    local tn = requireTableName(tableName)
    if type(body) ~= "table" or body.pk == nil or body.data == nil then validationError("Missing pk or data") end

    local whereClause, keyValues = primaryKeyMatch(body)
    local write = columnWrites(body.data, body.nulls)
    local setClauses = {}
    for index, column in ipairs(write.columns) do
        setClauses[index] = column .. (write.isNull[index] and " = NULL" or " = ?")
    end

    local sql = "UPDATE " .. tn .. " SET " .. table.concat(setClauses, ", ") .. " WHERE " .. whereClause .. " LIMIT 1"
    local affected = dbExecute(sql, appendAll(write.values, keyValues))
    -- Some drivers count changed rows, not matched ones: an UPDATE that writes
    -- the values already stored reports 0, so probe before calling it missing.
    if affected == 0 and not rowExists(tn, whereClause, keyValues) then rowNotFound() end
    return { success = true, affectedRows = affected }
end

local function apiDelete(tableName, body)
    local tn = requireTableName(tableName)
    if type(body) ~= "table" or body.pk == nil then validationError("Missing primary key") end

    local whereClause, keyValues = primaryKeyMatch(body)
    local affected = dbExecute("DELETE FROM " .. tn .. " WHERE " .. whereClause .. " LIMIT 1", keyValues)
    if affected == 0 then rowNotFound() end
    return { success = true, affectedRows = affected }
end

local function apiConnection()
    return { connected = true }
end

-- ─── URL query string parser ───────────────────────────────────────

local function parseQuery(queryString)
    local params = {}
    if not queryString then return params end
    for k, v in queryString:gmatch("([^&=]+)=([^&]*)") do
        v = v:gsub("%+", " ")
        params[k] = v:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end)
    end
    return params
end

-- ─── Frontend HTML ─────────────────────────────────────────────────

local function getStudioHTML()
    local resourcePath = GetResourcePath(GetCurrentResourceName())
    local f = io.open(resourcePath .. "/studio.html", "r")
    if f then
        local content = f:read("*a")
        f:close()
        return content
    end
    return "<html><body><h1>OrvexORM Studio</h1><p>studio.html not found</p></body></html>"
end

-- ─── HTTP Handler ──────────────────────────────────────────────────

local function correlationIdFrom(req)
    local headers = req.headers or {}
    local supplied = headers["x-correlation-id"] or headers["X-Correlation-Id"]
    if type(supplied) == "string" and supplied:match("^[%w%-_]+$") and #supplied <= 80 then return supplied end
    return Errors.generateId("REQ")
end

-- Every Studio response carries these headers; each responder adds its own.
---@param extra table<string, string>
---@return table<string, string> headers a new table, `extra` is not modified
local function securityHeaders(extra)
    local headers = {
        ["Cache-Control"] = "no-store",
        ["X-Content-Type-Options"] = "nosniff",
        ["X-Frame-Options"] = "DENY",
        ["Referrer-Policy"] = "no-referrer",
        ["Cross-Origin-Resource-Policy"] = "same-origin",
        ["Cross-Origin-Opener-Policy"] = "same-origin",
    }
    for name, value in pairs(extra) do headers[name] = value end
    return headers
end

-- Responses that are not the page must never run or embed anything.
local DENY_ALL_CSP = "default-src 'none'; frame-ancestors 'none'"

---@param extraHeaders table<string, string>|nil
local function sendJson(res, status, payload, correlationId, extraHeaders)
    local headers = {
        ["Content-Type"] = "application/json; charset=utf-8",
        ["Content-Security-Policy"] = DENY_ALL_CSP,
        ["X-Correlation-Id"] = correlationId,
    }
    for name, value in pairs(extraHeaders or {}) do headers[name] = value end
    res.writeHead(status, securityHeaders(headers))
    res.send(jsonEncode(payload))
end

---@param allowedMethods string[] sorted method names for the Allow header
local function sendMethodNotAllowed(res, allowedMethods, correlationId)
    local payload = { success = false, error = {
        code = "METHOD_NOT_ALLOWED",
        message = "This action is not available here.",
        retryable = false,
    } }
    sendJson(res, 405, payload, correlationId, { Allow = table.concat(allowedMethods, ", ") })
end

local function sendError(res, thrown, context)
    local appError = Errors.normalize(thrown)
    local errorId = appError.status >= 500 and Errors.generateId("ERR") or nil
    if not context.quiet then
        local logContext = {
            errorId = errorId,
            correlationId = context.correlationId,
            errorCode = appError.code,
            route = context.route,
            method = context.method,
            technicalMessage = appError.technicalMessage,
            stack = context.stack,
        }
        if appError.level == "error" then Logger.error("Studio request failed", logContext)
        elseif appError.level == "warn" then Logger.warn("Studio request rejected", logContext) end
    end
    sendJson(res, appError.status, Errors.toResponse(appError, errorId), context.correlationId)
end

-- Inactive Studio and refused addresses: reveal nothing and log nothing,
-- so the public game port cannot be used to flood the console.
local function sendSilentNotFound(res)
    res.writeHead(404, securityHeaders({
        ["Content-Type"] = "text/plain; charset=utf-8",
        ["Content-Security-Policy"] = DENY_ALL_CSP,
    }))
    res.send("Not Found")
end

local function contentSecurityPolicy(nonce)
    return table.concat({
        "default-src 'none'",
        "connect-src 'self'",
        "img-src 'self' data:",
        ("style-src 'nonce-%s'"):format(nonce),
        ("script-src 'nonce-%s'"):format(nonce),
        "frame-ancestors 'none'",
        "base-uri 'none'",
        "form-action 'none'",
    }, "; ")
end

local function sendStudioPage(res)
    local nonce = generateNonce()
    res.writeHead(200, securityHeaders({
        ["Content-Type"] = "text/html; charset=utf-8",
        ["Content-Security-Policy"] = contentSecurityPolicy(nonce),
        ["Permissions-Policy"] = "camera=(), microphone=(), geolocation=()",
    }))
    res.send((getStudioHTML():gsub("{{NONCE}}", nonce)))
end

local function headerValue(headers, name)
    for key, value in pairs(headers) do
        if type(key) == "string" and key:lower() == name then return value end
    end
    return nil
end

local function isPageRoute(path) return path == "/" or path == "" end

local PAGE_METHODS = { "GET", "HEAD" }

local function isPageMethod(method) return method == "GET" or method == "HEAD" end

-- Refused before any counting: see "Host and Fetch Metadata checks".
local function isTrustedOrigin(headers)
    if not isHostAllowed(hostFromHeader(headerValue(headers, "host"))) then return false end
    local fetchSite = headerValue(headers, "sec-fetch-site")
    return not (type(fetchSite) == "string" and fetchSite:lower() == "cross-site")
end

-- The header is the only accepted carrier for API calls. The query-string
-- token is tolerated on the page route only, for the URL printed in the console.
---@return string|nil token
---@return boolean fromHeader true when the token came from X-Studio-Token
local function requestTokenFrom(req, path, params)
    local token = headerValue(req.headers or {}, "x-studio-token")
    if token then return token, true end
    if isPageRoute(path) then return params.token, false end
    return nil, false
end

-- Only a supplied header token fills the lockout. Any web page can make the
-- browser load `/?token=x`, but cannot set X-Studio-Token without a CORS
-- preflight, so a query-string token only feeds its own, looser throttle.
-- A token-less reload is not a guess and must not lock the operator out.
local function isSuppliedToken(token) return token ~= nil and token ~= "" end

local function hasRequestBody(method)
    return method == "POST" or method == "PUT" or method == "DELETE"
end

---@return integer|nil length the declared Content-Length, nil for a chunked body
local function declaredBodyLength(headers)
    local transferEncoding = headerValue(headers, "transfer-encoding")
    if type(transferEncoding) == "string" and transferEncoding:lower():find("chunked", 1, true) then return nil end
    return tonumber(headerValue(headers, "content-length")) or 0
end

-- FXServer has no req.body: it hands the complete body to the callback given
-- to req.setDataHandler, and only when the request has one (Content-Length
-- > 0 or chunked). Without a body that callback never runs, so answer at once.
-- A declared oversize is refused before buffering; a chunked one on delivery.
local function readRequestBody(req, onBody, onTooLarge)
    local declared = declaredBodyLength(req.headers or {})
    if (declared and declared <= 0) or type(req.setDataHandler) ~= "function" then return onBody("") end
    if declared and declared > MAX_BODY_BYTES then return onTooLarge() end
    req.setDataHandler(function(data)
        if type(data) ~= "string" or #data > MAX_BODY_BYTES then return onTooLarge() end
        onBody(data)
    end)
end

-- Each handler receives (tableName, params, body); tableName is the route capture.
local API_ROUTES = {
    { pattern = "^/api/tables$", methods = { GET = function() return apiTables() end } },
    { pattern = "^/api/tables/([^/]+)/schema$", methods = { GET = function(tn) return apiSchema(tn) end } },
    { pattern = "^/api/tables/([^/]+)/count$", methods = { GET = function(tn) return apiCount(tn) end } },
    { pattern = "^/api/tables/([^/]+)/rows$", methods = {
        GET = function(tn, params) return apiRows(tn, params) end,
        POST = function(tn, _, body) return apiInsert(tn, body) end,
        PUT = function(tn, _, body) return apiUpdate(tn, body) end,
        DELETE = function(tn, _, body) return apiDelete(tn, body) end,
    } },
    { pattern = "^/api/connection$", methods = { GET = function() return apiConnection() end } },
}

---@return table|nil route
---@return string|nil tableName the table capture; the whole path on routes without one
local function findApiRoute(path)
    for _, route in ipairs(API_ROUTES) do
        local matched = path:match(route.pattern)
        if matched then return route, matched end
    end
    return nil, nil
end

local function respondToApi(res, handler, request, context)
    local stack
    local ok, result = xpcall(function() return handler(request.tableName, request.params, request.body) end, function(thrown)
        stack = debug and debug.traceback and debug.traceback("", 2) or nil
        return thrown
    end)
    if ok then return sendJson(res, 200, result, context.correlationId) end
    context.stack = stack
    sendError(res, result, context)
end

local MAX_PATH_LENGTH = 2048

---@return string|nil path nil when the request path exceeds MAX_PATH_LENGTH
---@return table params the decoded query string
local function parseRequestPath(rawPath)
    if #rawPath > MAX_PATH_LENGTH then return nil, {} end
    local path, queryString = rawPath:match("^([^?]*)%??(.*)$")
    return path, parseQuery(queryString)
end

local function withQuiet(context, quiet)
    return { correlationId = context.correlationId, route = context.route, method = context.method, quiet = quiet }
end

-- The lockout refuses every request, the valid token included: answering a
-- right guess differently would let the guesser go on past the lockout.
---@return boolean rejected true when a 429 was sent
local function rejectLockedOut(res, address, context)
    if not isLockedOut(address) then return false end
    sendError(res, Errors.new("RATE_LIMITED", "Studio token lockout"), withQuiet(context, not claimLockoutReport(address)))
    return true
end

-- Throttles apply to unauthenticated requests only, so token-less requests
-- from a hostile page cannot shut a valid token out.
---@return boolean rejected true when a 429 was sent
local function rejectThrottled(res, address, context, queryTokenSupplied)
    local exceeded, firstRateRejection = exceedsRequestLimit(address)
    if exceeded then
        sendError(res, Errors.new("RATE_LIMITED", "Studio request rate exceeded"), withQuiet(context, not firstRateRejection))
        return true
    end
    if queryTokenSupplied and isQueryTokenThrottled(address) then
        sendError(res, Errors.new("RATE_LIMITED", "Studio query-string token throttled"), withQuiet(context, true))
        return true
    end
    return false
end

local function rejectToken(res, address, context, token, fromHeader)
    if isSuppliedToken(token) then
        if fromHeader then registerFailure(address) else registerQueryTokenFailure(address) end
    end
    sendError(res, Errors.new("FORBIDDEN", "Invalid or missing Studio token"), context)
end

local function serveApi(req, res, path, params, context)
    local route, tableName = findApiRoute(path)
    if not route then return sendError(res, Errors.new("NOT_FOUND", "Unknown Studio route"), context) end
    local handler = route.methods[context.method]
    if not handler then return sendMethodNotAllowed(res, sortedKeys(route.methods), context.correlationId) end
    if not hasRequestBody(context.method) then
        return respondToApi(res, handler, { tableName = tableName, params = params }, context)
    end

    -- The token was verified before: an unauthenticated body is never read.
    readRequestBody(req, function(rawBody)
        local body = jsonDecode(rawBody)
        if rawBody ~= "" and body == nil then
            return sendError(res, Errors.new("VALIDATION_ERROR", "Malformed JSON body"), context)
        end
        respondToApi(res, handler, { tableName = tableName, params = params, body = body }, context)
    end, function()
        sendError(res, Errors.new("VALIDATION_ERROR", "Studio request body exceeds the size limit"), context)
    end)
end

local function handleRequest(req, res)
    if not studioActive then return sendSilentNotFound(res) end
    local address = hostFromAddress(req.address)
    if not isAddressAllowed(address) or not isTrustedOrigin(req.headers or {}) then return sendSilentNotFound(res) end

    local method = req.method or "GET"
    local path, params = parseRequestPath(req.path or "/")
    local context = { correlationId = correlationIdFrom(req), route = path or "[oversized]", method = method }
    local token, fromHeader = nil, false
    if path then token, fromHeader = requestTokenFrom(req, path, params) end
    if rejectLockedOut(res, address, context) then return end
    local queryTokenSupplied = not fromHeader and isSuppliedToken(token)
    -- A throttled query-string token is refused even when right, or the
    -- answer would still tell a valid token from a wrong one.
    local authenticated = constantTimeEquals(token, studioToken)
        and not (queryTokenSupplied and isQueryTokenThrottled(address))
    if not authenticated and rejectThrottled(res, address, context, queryTokenSupplied) then
        -- A header guess still counts, or filling the rate limit first would
        -- keep the lockout from ever engaging.
        if fromHeader and isSuppliedToken(token) then registerFailure(address) end
        return
    end

    if not path then
        return sendError(res, Errors.new("VALIDATION_ERROR", "Request path exceeds the size limit"), context)
    end
    if os.time() >= studioTokenExpiresAt then
        studioActive = false
        studioToken = nil
        return sendError(res, Errors.new("AUTHENTICATION_REQUIRED", "Studio token expired"), context)
    end
    if not authenticated then return rejectToken(res, address, context, token, fromHeader) end
    failedAttempts[address] = nil

    if not isPageRoute(path) then return serveApi(req, res, path, params, context) end
    if not isPageMethod(method) then return sendMethodNotAllowed(res, PAGE_METHODS, context.correlationId) end
    sendStudioPage(res)
end

-- ─── Register HTTP handler ─────────────────────────────────────────

SetHttpHandler(handleRequest)

-- ─── Console command ───────────────────────────────────────────────

local function resetSession()
    studioActive = false
    studioToken = nil
    studioTokenExpiresAt = 0
    allowedAddresses = {}
    allowedHostNames = {}
    failedAttempts = {}
    requestWindows = {}
    queryTokenFailures = {}
end

-- Expiry is only applied when a request arrives: a session nobody used
-- after its lifetime is still flagged active, but it is over.
local function isSessionLive()
    return studioActive and os.time() < studioTokenExpiresAt
end

RegisterCommand("orvexstudio", function(source, args)
    if source ~= 0 then
        print("^1[OrvexORM Studio] Console only.^0")
        return
    end

    local action = args[1]

    if action == "stop" then
        if not studioActive then
            print("^1[OrvexORM Studio] Not running.^0")
            return
        end
        resetSession()
        print("^2[OrvexORM Studio]^0 Studio stopped.")
        return
    end

    if isSessionLive() then
        print("^3[OrvexORM Studio] Already running. Use 'orvexstudio stop' to stop.^0")
        return
    end
    resetSession()

    -- Activate
    local token, tokenError = generateToken()
    if not token then
        Logger.error("Studio activation refused", { technicalMessage = tokenError })
        print("^1[OrvexORM Studio] " .. tokenError .. "^0")
        return
    end
    prepareNonceSource(token)
    local allowListLabel
    allowedAddresses, allowListLabel = loadAllowList()
    allowedHostNames = loadAllowedHostNames()
    studioToken = token
    studioTokenExpiresAt = os.time() + TOKEN_LIFETIME_SECONDS
    studioActive = true

    -- Get the resource HTTP endpoint
    local endpoint = GetCurrentResourceName()

    print("")
    print("^5══════════════════════════════════════════════════^0")
    print("^5  OrvexORM Studio^0")
    print("^5══════════════════════════════════════════════════^0")
    print("")
    print("^2  URL : ^6http://localhost:30120/" .. endpoint .. "/?token=" .. studioToken .. "^0")
    print("^1  This URL holds the token: console output may be mirrored to txAdmin and log files, stop the Studio when done.^0")
    print("")
    print("^2  Allowed addresses : ^6" .. (allowListLabel ~= "" and allowListLabel or "none") .. "^0 (convar orvex_studio_allow)")
    print("")
    print("^3  Open it as localhost or by IP address: other host names need the convar orvex_studio_host.^0")
    print("^3  The allowlist and the lockout use the TCP peer address (req.address).^0")
    print("^3  Behind a reverse proxy on the same host every client looks like 127.0.0.1:^0")
    print("^3  the loopback default then admits everyone the proxy serves.^0")
    print("")
    print("^3  Share this URL only with trusted people.^0")
    print("^3  Traffic is plain HTTP: from a remote machine, use an SSH tunnel^0")
    print("^3  (ssh -L 30120:127.0.0.1:30120 user@server) instead of widening the allowlist.^0")
    print("^3  Stop the Studio as soon as you are done.^0")
    print("^3  Type 'orvexstudio stop' to stop.^0")
    print("^3  This Studio session expires after 30 minutes.^0")
    print("")
    print("^5══════════════════════════════════════════════════^0")
    print("")
end, true)
