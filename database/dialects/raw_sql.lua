-- database/dialects/raw_sql.lua
-- Grammars for the SQL text read back from information_schema and spliced into DDL
-- (CHANGE COLUMN of the MariaDB < 10.5.2 rename): column types, expression
-- defaults, ON UPDATE expressions, character sets and collations. Anything outside
-- these grammars is refused before it reaches the server. Pure functions.

local Helpers = OrvexHelpers or require("utils.helpers")
local SqlLexer = OrvexSqlLexer or require("utils.sql_lexer")

local ensure = Helpers.ensure

---@class OrvexDialectRawSql
local RawSql = {}

--- Words allowed after a column type and its arguments.
local TYPE_MODIFIERS = { unsigned = true, signed = true, zerofill = true }
--- Expression defaults spliced as they are; any other expression is wrapped in
--- parentheses (MySQL 8.0.13+, MariaDB 10.2+).
local BARE_DEFAULTS = {
    "^current_timestamp$", "^current_timestamp%(%d?%)$", "^now%(%d?%)$",
    "^localtime$", "^localtime%(%d?%)$", "^localtimestamp$", "^localtimestamp%(%d?%)$",
    "^current_date$", "^curdate%(%)$",
}
local ON_UPDATE_FORMS = { "^current_timestamp$", "^current_timestamp%(%d?%)$" }
--- Stands for one string literal in the skeleton of a column type.
local LITERAL = "\1"

---@param text string
---@param forms string[]
---@return boolean
local function matchesAny(text, forms)
    local lower = text:lower()
    for _, form in ipairs(forms) do
        if lower:match(form) then return true end
    end
    return false
end

-- ─── Column types ─────────────────────────────────────────────────

--- Code of `text` with every closed single-quoted string replaced by LITERAL, or nil
--- when it holds a comment, an unterminated string or another kind of quoted run.
---@param text string
---@param rules OrvexLexerRules
---@return string|nil
local function skeleton(text, rules)
    local parts = {}
    for _, span in ipairs(SqlLexer.spans(text, rules)) do
        local piece = text:sub(span.from, span.to)
        if span.kind == "code" then
            parts[#parts + 1] = piece
        elseif span.kind == "string" and not span.unterminated and piece:sub(1, 1) == "'" then
            parts[#parts + 1] = LITERAL
        else
            return nil
        end
    end
    return table.concat(parts)
end

--- Whether the inside of a type's parentheses is `n`, `n, m` or a list of literals.
---@param inner string
---@return boolean
local function validArguments(inner)
    if inner:match("^%s*%d+%s*$") or inner:match("^%s*%d+%s*,%s*%d+%s*$") then return true end
    local compact = inner:gsub("%s", "")
    return compact:sub(-1) == LITERAL and compact:gsub(LITERAL .. ",", "") == LITERAL
end

--- A column type as information_schema writes it: one type word, optional arguments
--- (`(n)`, `(n,m)` or a list of string literals for ENUM / SET), then only UNSIGNED,
--- SIGNED or ZEROFILL. Comments, commas outside the parentheses and anything else
--- are refused.
---@param rawType any
---@param rules OrvexLexerRules
---@return string
function RawSql.columnType(rawType, rules)
    ensure(type(rawType) == "string" and rawType ~= "", "a column type is required")
    local function refuse() error(("[OrvexORM] refusing the column type '%s'"):format(rawType), 0) end
    local code = skeleton(rawType, rules)
    local rest = code and code:match("^%s*[%a][%w_]*%s*(.*)$")
    if not rest then refuse() end
    local arguments, after = rest:match("^(%b())%s*(.*)$")
    if arguments then
        if not validArguments(arguments:sub(2, -2)) then refuse() end
        rest = after
    end
    for word in rest:gmatch("%S+") do
        if not TYPE_MODIFIERS[word:lower()] then refuse() end
    end
    return rawType
end

-- ─── Expressions ──────────────────────────────────────────────────

--- Whether the code of `text` is one expression: no comment, no unterminated quoted
--- run, no `;`, balanced parentheses and no comma outside them.
---@param text string
---@param rules OrvexLexerRules
---@return boolean
local function singleExpression(text, rules)
    local spans = SqlLexer.spans(text, rules)
    for _, span in ipairs(spans) do
        if span.kind == "comment" or span.unterminated then return false end
    end
    local depth = 0
    for c in SqlLexer.codeOfSpans(text, spans):gmatch(".") do
        if c == "(" then
            depth = depth + 1
        elseif c == ")" then
            depth = depth - 1
            if depth < 0 then return false end
        elseif c == ";" or (c == "," and depth == 0) then
            return false
        end
    end
    return depth == 0
end

--- SQL of an expression default read by introspection: CURRENT_TIMESTAMP and its
--- kin as they are, any other single expression in parentheses.
---@param text any
---@param rules OrvexLexerRules
---@return string
function RawSql.defaultExpression(text, rules)
    ensure(type(text) == "string" and text ~= "", "an expression DEFAULT is required")
    if matchesAny(text, BARE_DEFAULTS) then return text end
    ensure(singleExpression(text, rules), ("refusing the DEFAULT expression '%s'"):format(text))
    return "(" .. text .. ")"
end

---@param text any
---@return string
function RawSql.onUpdateExpression(text)
    ensure(type(text) == "string" and matchesAny(text, ON_UPDATE_FORMS),
        ("refusing the ON UPDATE expression '%s' (CURRENT_TIMESTAMP[(n)] only)"):format(tostring(text)))
    return text
end

---@param name any
---@param label "character set"|"collation"
---@return string
function RawSql.name(name, label)
    ensure(type(name) == "string" and name:match("^[%w_]+$") ~= nil, ("refusing the %s '%s'"):format(label, tostring(name)))
    return name
end

OrvexDialectRawSql = RawSql
return RawSql
