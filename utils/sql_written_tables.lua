-- utils/sql_written_tables.lua
-- Tables a raw SQL statement writes, for cache invalidation (plan 2.0 §2.6): read on
-- the code of the statement only (utils/sql_lexer.lua blanks strings and comments),
-- with identifiers in backticks (MySQL) or double quotes (PostgreSQL).

local Lexer = OrvexSqlLexer or require("utils.sql_lexer")

local string_byte = string.byte
local string_find = string.find
local string_match = string.match
local string_sub = string.sub
local string_upper = string.upper

---@class OrvexSqlWrittenTables
local WrittenTables = {}

local IDENTIFIER = "([%w_$`\"%.]+)"

--- Single-table write forms, matched against the upper-cased code. The ONLY forms
--- (PostgreSQL) come first: `ONLY` would otherwise be read as the table name.
local ONLY_FORMS = {
    "^DELETE%s+FROM%s+ONLY%s+" .. IDENTIFIER,
    "^TRUNCATE%s+TABLE%s+ONLY%s+" .. IDENTIFIER,
    "^TRUNCATE%s+ONLY%s+" .. IDENTIFIER,
}
local WRITE_FORMS = {
    "^INSERT%s+INTO%s+" .. IDENTIFIER,
    "^INSERT%s+IGNORE%s+INTO%s+" .. IDENTIFIER,
    "^REPLACE%s+INTO%s+" .. IDENTIFIER,
    "^DELETE%s+FROM%s+" .. IDENTIFIER,
    "^TRUNCATE%s+TABLE%s+" .. IDENTIFIER,
    "^TRUNCATE%s+" .. IDENTIFIER,
}
local WRITE_WORDS = { "INSERT", "UPDATE", "DELETE", "REPLACE" }

--- Table name without its quotes and schema: `db`.`users` and "public"."users" give users.
---@param identifier string
---@return string
function WrittenTables.bareTableName(identifier)
    local name = identifier:gsub("[`\"]", "")
    return string_match(name, "([^%.]+)$") or name
end

---@param upper string upper-cased code
---@return boolean
local function hasWriteWord(upper)
    for _, word in ipairs(WRITE_WORDS) do
        if string_find(upper, "%f[%w]" .. word .. "%f[%W]") then return true end
    end
    return false
end

--- The table of `UPDATE [ONLY] <table> SET`, or nil for a multi-table UPDATE.
---@param upper string
---@param code string
---@param rules OrvexLexerRules
---@return string|nil
local function updatedTable(upper, code, rules)
    local first, last = string_find(upper, "^UPDATE%s+")
    if not first then return nil end
    if rules.onlyKeyword then last = select(2, string_find(upper, "^ONLY%s+", last + 1)) or last end
    local setAt = string_find(upper, "%sSET%s", last)
    if not setAt then return nil end
    local target = string_sub(upper, last + 1, setAt - 1)
    if string_find(target, ",", 1, true) or string_find(target, "%f[%w]JOIN%f[%W]") then return nil end
    local identifier = string_match(string_sub(code, last + 1, setAt - 1), "^" .. IDENTIFIER .. "%s*$")
    return identifier and WrittenTables.bareTableName(identifier) or nil
end

---@param upper string
---@param code string
---@param forms string[]
---@return string|nil
local function formTable(upper, code, forms)
    for _, form in ipairs(forms) do
        local start, finish = string_find(upper, form)
        if start then return WrittenTables.bareTableName(string_match(string_sub(code, start, finish), IDENTIFIER .. "$")) end
    end
    return nil
end

--- TRUNCATE a, b or TRUNCATE a CASCADE (PostgreSQL): more tables than the first one
--- are emptied, so the caller flushes everything.
---@param upper string
---@return boolean
local function truncatesSeveral(upper)
    return string_find(upper, ",", 1, true) ~= nil or string_find(upper, "%f[%w]CASCADE%f[%W]") ~= nil
end

local SEMICOLON = 59

--- `text` without its trailing whitespace and semicolons. A backward scan: an anchored
--- `[%s;]+$` pattern would be tried at every position (quadratic on long blank runs).
---@param text string
---@return string
local function trimTrailing(text)
    local last = #text
    while last > 0 do
        local byte = string_byte(text, last)
        if byte ~= SEMICOLON and not string_find(string_sub(text, last, last), "^%s") then break end
        last = last - 1
    end
    return string_sub(text, 1, last)
end

--- Whether `sql` holds a `;` before its trailing ones, and a string or quoted
--- identifier with a backslash. The lexer follows the default escaping (backslash
--- escapes in MySQL strings, standard_conforming_strings=on on PostgreSQL); under
--- NO_BACKSLASH_ESCAPES or ANSI_QUOTES the server may end such a string earlier and
--- read a second statement the lexer does not see.
---@param sql string
---@param spans OrvexLexerSpan[]
---@return boolean
local function escapingAmbiguous(sql, spans)
    if not string_find(trimTrailing(sql), ";", 1, true) then return false end
    for _, span in ipairs(spans) do
        local quoted = span.kind == "string" or span.kind == "identifier"
        if quoted and string_find(string_sub(sql, span.from, span.to), "\\", 1, true) then return true end
    end
    return false
end

--- Tables a statement may modify: an empty list for a read, nil when it cannot
--- tell (DDL, procedures, joins, several statements): callers then flush everything.
--- Strings and comments are ignored, so a `;` or a keyword inside them changes nothing,
--- unless a string holds a backslash (see escapingAmbiguous).
---@param sql string
---@param rules OrvexLexerRules
---@return string[]|nil
function WrittenTables.writtenTables(sql, rules)
    local spans = Lexer.spans(sql, rules)
    if escapingAmbiguous(sql, spans) then return nil end
    local code = trimTrailing(Lexer.codeOfSpans(sql, spans, true)):gsub("^%s+", "")
    if string_find(code, ";", 1, true) then return nil end
    local upper = string_upper(code)
    local verb = Lexer.sqlVerb(code, rules)
    if verb == "WITH" then return not hasWriteWord(upper) and {} or nil end
    -- EXPLAIN ANALYZE runs the statement it explains: a write there may change any table.
    if verb == "EXPLAIN" then return not hasWriteWord(upper) and {} or nil end
    if Lexer.isReadVerb(verb) then return {} end
    if verb == "TRUNCATE" and truncatesSeveral(upper) then return nil end

    local updated = updatedTable(upper, code, rules)
    if updated then return { updated } end
    if string_find(upper, "^DELETE") and (string_find(upper, "%f[%w]JOIN%f[%W]") or string_find(upper, "%f[%w]USING%f[%W]")) then
        return nil
    end
    local written = (rules.onlyKeyword and formTable(upper, code, ONLY_FORMS)) or formTable(upper, code, WRITE_FORMS)
    return written and { written } or nil
end

OrvexSqlWrittenTables = WrittenTables
return WrittenTables
