-- database/dialects/shared.lua
-- Pieces common to the dialects of database/dialects/: argument checks, column
-- description (OrvexColumnSpec) normalisation, default literals, index names and
-- the parsing shared by the introspection readers. Pure functions, no database.

local Helpers = OrvexHelpers or require("utils.helpers")

local ensure = Helpers.ensure
local assertId = Helpers.assertSafeIdentifier

---@class OrvexColumnSpec
---@field name string
---@field type "increments"|"bigIncrements"|"string"|"text"|"integer"|"bigInteger"|"float"|"double"|"boolean"|"json"|"date"|"datetime"|"timestamp"|"enum"|"binary"
---@field length? integer VARCHAR length (string), 255 by default
---@field nullable? boolean true by default, false for a primary or auto-increment column
---@field default? string|number|boolean|{ expression: "CURRENT_TIMESTAMP" }
---@field unsigned? boolean
---@field primary? boolean
---@field unique? boolean
---@field autoIncrement? boolean
---@field enumValues? string[]
---@field caseSensitive? boolean string only: compared with its case (utf8mb4_bin on MySQL, no LOWER() index on PostgreSQL)

---@class OrvexIndexSpec
---@field name? string default: idx_/uq_<cols> (MySQL), <table>_<cols>_idx|_key (PostgreSQL)
---@field columns string[]
---@field unique? boolean
---@field caseSensitive? boolean PostgreSQL: index the plain column even when it is a `string` one (no LOWER)

---@class OrvexForeignKeySpec
---@field column string
---@field refTable string
---@field refColumn string
---@field onDelete? string CASCADE (default), SET NULL, SET DEFAULT, RESTRICT or NO ACTION
---@field onUpdate? string same actions, CASCADE by default

---@class OrvexColumnInfo
---@field name string
---@field rawType string e.g. "tinyint(1)", "character varying(255)"
---@field type string logical type (OrvexColumnSpec type, "decimal", or the raw base type)
---@field nullable boolean
---@field default string|nil literal value, or SQL text when defaultIsExpression
---@field defaultIsExpression boolean
---@field primary boolean
---@field autoIncrement boolean
---@field onUpdateCurrentTimestamp boolean
---@field onUpdateExpression? string e.g. "current_timestamp(3)" (MySQL / MariaDB)
---@field charset? string character set of a text column (MySQL / MariaDB)
---@field collation? string collation of a text column (MySQL / MariaDB)
---@field comment? string column comment (MySQL / MariaDB)
---@field generationExpression? string expression of a generated (VIRTUAL / STORED) column
---@field invisible? boolean INVISIBLE column (MySQL 8.0.23+, MariaDB 10.3+)
---@field enumValues? string[]

---@class OrvexDialectShared
local Shared = {}

local COLUMN_TYPES = {
    increments = true, bigIncrements = true, string = true, text = true, integer = true, bigInteger = true,
    float = true, double = true, boolean = true, json = true, date = true, datetime = true,
    timestamp = true, enum = true, binary = true,
}
local DEFAULT_VARCHAR_LENGTH = 255
local DIRECTIONS = { ASC = true, DESC = true }
local EQUALITY_OPERATORS = { ["="] = true, ["!="] = true, ["<>"] = true, IN = true, ["NOT IN"] = true }
local DEFAULT_EXPRESSIONS = { CURRENT_TIMESTAMP = true }
local UNSIGNED_TYPES = { integer = true, bigInteger = true }
local FOREIGN_KEY_ACTIONS = { CASCADE = true, ["SET NULL"] = true, ["SET DEFAULT"] = true, RESTRICT = true, ["NO ACTION"] = true }
local DEFAULT_FOREIGN_KEY_ACTION = "CASCADE"
--- Length of the hash suffix of a shortened name: "_" and 8 hex digits.
local HASH_SUFFIX_LENGTH = 9
local FNV_OFFSET, FNV_PRIME, UINT32 = 2166136261, 16777619, 0xffffffff

-- ─── Argument checks ──────────────────────────────────────────────

---@param value any
---@param label string
local function ensureCount(value, label)
    ensure(math.type(value) == "integer" and value >= 0,
        ("%s must be a non-negative integer, got '%s'"):format(label, tostring(value)))
end

--- Paging values are spliced into the SQL: only non-negative integers get there.
---@param limit any
---@param offset any
function Shared.checkPaging(limit, offset)
    if limit ~= nil then ensureCount(limit, "limit") end
    if offset ~= nil then ensureCount(offset, "offset") end
end

---@param direction any
---@return "ASC"|"DESC"
function Shared.direction(direction)
    local upper = type(direction) == "string" and direction:upper() or nil
    ensure(DIRECTIONS[upper], ("order direction must be ASC or DESC, got '%s'"):format(tostring(direction)))
    return upper
end

---@param op any
---@param count? integer number of values of an IN list
---@return string op upper-cased
---@return boolean isList
function Shared.equalityOperator(op, count)
    local upper = type(op) == "string" and op:upper() or nil
    ensure(EQUALITY_OPERATORS[upper], ("stringEquals takes =, !=, <>, IN or NOT IN, got '%s'"):format(tostring(op)))
    local isList = upper == "IN" or upper == "NOT IN"
    if isList then ensure(math.type(count) == "integer" and count > 0, "an IN list needs at least one value") end
    return upper, isList
end

---@param n integer
---@param placeholder string
---@return string
function Shared.repeatList(n, placeholder)
    local parts = {}
    for i = 1, n do parts[i] = placeholder end
    return table.concat(parts, ", ")
end

---@param d OrvexDialect
---@param names string[]
---@return string
function Shared.quotedList(d, names)
    local quoted = {}
    for i, name in ipairs(names) do quoted[i] = d:quoteId(name) end
    return table.concat(quoted, ", ")
end

---@param tableName string
---@param keys string[]
function Shared.checkUpsert(tableName, keys)
    assertId(tableName)
    ensure(type(keys) == "table" and #keys > 0, ("upsert('%s') needs at least one column"):format(tostring(tableName)))
end

-- ─── Column descriptions ──────────────────────────────────────────

--- Copy of `spec` with the sugar resolved: increments -> unsigned auto-increment
--- primary integer, nullable defaulted, every field checked.
---@param spec OrvexColumnSpec
---@param maxVarchar integer
---@return OrvexColumnSpec
function Shared.normalizeSpec(spec, maxVarchar)
    ensure(type(spec) == "table", "a column description must be a table")
    assertId(spec.name)
    ensure(COLUMN_TYPES[spec.type], ("column '%s': unknown column type '%s'"):format(spec.name, tostring(spec.type)))
    local out = Helpers.shallowCopy(spec)
    if spec.type == "increments" or spec.type == "bigIncrements" then
        out.type = spec.type == "increments" and "integer" or "bigInteger"
        out.unsigned, out.autoIncrement, out.primary = true, true, true
    end
    if out.nullable == nil then out.nullable = not (out.primary or out.autoIncrement) end
    if out.type == "string" then
        out.length = out.length or DEFAULT_VARCHAR_LENGTH
        ensure(math.type(out.length) == "integer" and out.length >= 1 and out.length <= maxVarchar,
            ("column '%s': VARCHAR length must be an integer between 1 and %d"):format(spec.name, maxVarchar))
    end
    ensure(not out.caseSensitive or out.type == "string",
        ("column '%s': caseSensitive only applies to string columns, not %s"):format(spec.name, out.type))
    ensure(not out.unsigned or UNSIGNED_TYPES[out.type],
        ("column '%s': unsigned only applies to integer columns, not %s"):format(spec.name, out.type))
    if out.type == "enum" then
        ensure(type(out.enumValues) == "table" and #out.enumValues > 0,
            ("column '%s': enum requires at least one value"):format(spec.name))
        ensure(not Helpers.hasArrayHole(out.enumValues), ("column '%s': the enum values have a nil hole"):format(spec.name))
    end
    return out
end

--- SQL of a declared default. Only strings, booleans, finite numbers and the
--- CURRENT_TIMESTAMP expression are accepted: nothing else reaches the DDL.
---@param spec OrvexColumnSpec
---@param quoteLiteral fun(value: string): string
---@param booleanLiteral fun(value: boolean): string
---@return string
function Shared.defaultLiteral(spec, quoteLiteral, booleanLiteral)
    local default = spec.default
    if type(default) == "table" and DEFAULT_EXPRESSIONS[default.expression] then return default.expression end
    if type(default) == "boolean" then return booleanLiteral(default) end
    if spec.type == "boolean" and (default == 0 or default == 1) then return booleanLiteral(default == 1) end
    if type(default) == "string" then return quoteLiteral(default) end
    if Helpers.isFiniteNumber(default) then return tostring(default) end
    error(("[OrvexORM] Invalid DEFAULT for column '%s': expected a string, a boolean, a finite number or "
        .. "{ expression = \"CURRENT_TIMESTAMP\" }, got %s"):format(spec.name, type(default)), 0)
end

---@param index OrvexIndexSpec
function Shared.checkIndex(index)
    ensure(type(index) == "table" and type(index.columns) == "table" and #index.columns > 0,
        "an index needs at least one column")
    ensure(not Helpers.hasArrayHole(index.columns), "the column list of an index has a nil hole")
    for _, column in ipairs(index.columns) do assertId(column) end
    if index.name ~= nil then assertId(index.name) end
end

---@param action any
---@param clause "ON DELETE"|"ON UPDATE"
---@return string
local function foreignKeyAction(action, clause)
    if action == nil then return DEFAULT_FOREIGN_KEY_ACTION end
    local upper = type(action) == "string" and action:upper() or nil
    ensure(FOREIGN_KEY_ACTIONS[upper], ("invalid %s action '%s' (CASCADE, SET NULL, SET DEFAULT, RESTRICT or NO ACTION)")
        :format(clause, tostring(action)))
    return upper
end

--- Copy of `fk` with its identifiers checked and its actions upper-cased, checked and
--- defaulted to CASCADE (like TableBuilder:foreignKey): only that copy reaches the DDL.
---@param fk OrvexForeignKeySpec
---@return OrvexForeignKeySpec
function Shared.checkForeignKey(fk)
    ensure(type(fk) == "table", "a foreign key description must be a table")
    assertId(fk.column)
    assertId(fk.refTable)
    assertId(fk.refColumn)
    return {
        column = fk.column, refTable = fk.refTable, refColumn = fk.refColumn,
        onDelete = foreignKeyAction(fk.onDelete, "ON DELETE"), onUpdate = foreignKeyAction(fk.onUpdate, "ON UPDATE"),
    }
end

--- `CONSTRAINT fk_<table>_<column> FOREIGN KEY (...) REFERENCES ... ON DELETE ... ON UPDATE ...`,
--- the same clause on every dialect; the generated name fits `d.limits.maxIdentifierLength`.
---@param d OrvexDialect
---@param tableName string
---@param fk OrvexForeignKeySpec
---@return string
function Shared.foreignKeyClause(d, tableName, fk)
    local checked = Shared.checkForeignKey(fk)
    local name = Shared.fitName(("fk_%s_%s"):format(tableName, checked.column), d.limits.maxIdentifierLength)
    return ("CONSTRAINT %s FOREIGN KEY (%s) REFERENCES %s (%s) ON DELETE %s ON UPDATE %s"):format(
        d:quoteId(name), d:quoteId(checked.column), d:quoteId(checked.refTable), d:quoteId(checked.refColumn),
        checked.onDelete, checked.onUpdate)
end

-- ─── Generated names ──────────────────────────────────────────────

--- FNV-1a hash of `text`, 8 hex digits.
---@param text string
---@return string
function Shared.hash(text)
    local h = FNV_OFFSET
    for i = 1, #text do h = ((h ~ text:byte(i)) * FNV_PRIME) & UINT32 end
    return ("%08x"):format(h)
end

--- A generated index or constraint name that fits `maxLength` bytes: kept when short
--- enough, otherwise cut and suffixed with a hash of the whole name (deterministic,
--- and two long names that share their first bytes stay distinct).
---@param name string
---@param maxLength integer
---@return string
function Shared.fitName(name, maxLength)
    if #name <= maxLength then return name end
    return name:sub(1, maxLength - HASH_SUFFIX_LENGTH) .. "_" .. Shared.hash(name)
end

--- A name given by the caller is never shortened: over the limit, it is refused
--- (PostgreSQL would truncate it silently, MySQL refuses it).
---@param name string
---@param maxLength integer
---@return string
function Shared.checkNameLength(name, maxLength)
    ensure(#name <= maxLength, ("identifier '%s' is %d bytes long, the limit is %d"):format(name, #name, maxLength))
    return name
end

--- Columns compared through LOWER() on PostgreSQL: declared `string` and not part of
--- the primary key (ADR 0007: primary keys stay case-sensitive, with `=`).
---@param columnTypes? table<string, string>
---@param primaryKey? string|string[]
---@return table<string, boolean>
function Shared.loweredColumns(columnTypes, primaryKey)
    local primary = {}
    if type(primaryKey) == "string" then primary[primaryKey] = true end
    if type(primaryKey) == "table" then
        for _, name in ipairs(primaryKey) do primary[name] = true end
    end
    local lowered = {}
    for name, columnType in pairs(columnTypes or {}) do
        if columnType == "string" and not primary[name] then lowered[name] = true end
    end
    return lowered
end

---@param specs OrvexColumnSpec[]
---@return string[]
function Shared.primaryColumns(specs)
    local names = {}
    for _, spec in ipairs(specs) do
        if spec.primary then names[#names + 1] = spec.name end
    end
    return names
end

-- ─── Server versions ──────────────────────────────────────────────

--- Whether `version` ("10.4.32-MariaDB") is older than major.minor.patch.
---@param version string|nil unknown versions are taken as recent
---@param major integer
---@param minor integer
---@param patch integer
---@return boolean
function Shared.versionBelow(version, major, minor, patch)
    local a, b, c = tostring(version or ""):match("^(%d+)%.(%d+)%.?(%d*)")
    if not a then return false end
    local actual = { tonumber(a), tonumber(b), tonumber(c) or 0 }
    local wanted = { major, minor, patch }
    for i = 1, 3 do
        if actual[i] ~= wanted[i] then return actual[i] < wanted[i] end
    end
    return false
end

-- ─── Introspection readers ────────────────────────────────────────

---@param value any "YES"/"NO" or a boolean (PostgreSQL)
---@return boolean
function Shared.yes(value)
    return value == true or value == "YES" or value == "t" or value == 1
end

OrvexDialectShared = Shared
return Shared
