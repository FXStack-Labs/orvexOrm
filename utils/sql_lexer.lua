-- utils/sql_lexer.lua
-- SQL lexer parameterised by dialect rules (plan 2.0 §2.6): it tells code from string
-- literals, quoted identifiers and comments, and answers what the ORM needs from raw
-- SQL: the statement verb, top-level lists, column lists to quote, the tables a
-- statement writes (cache invalidation) and the values of an ENUM / CHECK list.
-- It never rewrites placeholders: `?` -> `$n` is done by the driver only (ADR 0009).
-- No dependency: utils/helpers.lua delegates to it, so it loads first.

local string_byte = string.byte
local string_find = string.find
local string_match = string.match
local string_rep = string.rep
local string_sub = string.sub
local string_upper = string.upper
local table_concat = table.concat

---@class OrvexLexerRules
---@field name "mysql"|"postgres"
---@field stringQuotes table<string, boolean> characters that open a string literal
---@field identifierQuotes table<string, boolean> characters that open a quoted identifier
---@field backslashEscapes boolean a backslash escapes the next character in a string
---@field escapeStrings boolean E'...' strings honour backslash escapes (PostgreSQL)
---@field hashComments boolean `#` starts a comment (MySQL)
---@field dashCommentNeedsSpace boolean `--` is a comment only before whitespace (MySQL)
---@field executableComments boolean `/*! */` and `/*M! */` are code (MySQL / MariaDB)
---@field nestedComments boolean block comments nest (PostgreSQL)
---@field dollarQuotes boolean `$tag$ ... $tag$` strings (PostgreSQL)
---@field onlyKeyword boolean `UPDATE ONLY t`, `TRUNCATE ONLY t`... (PostgreSQL)

---@class OrvexLexerSpan
---@field kind "code"|"string"|"identifier"|"comment"
---@field from integer
---@field to integer
---@field unterminated? true the string, identifier or block comment never closes

---@class OrvexSqlLexer
local Lexer = {}

---@type table<string, OrvexLexerRules>
Lexer.RULES = {
    mysql = {
        name = "mysql",
        stringQuotes = { ["'"] = true, ['"'] = true },
        identifierQuotes = { ["`"] = true },
        backslashEscapes = true, escapeStrings = false,
        hashComments = true, dashCommentNeedsSpace = true, executableComments = true,
        nestedComments = false, dollarQuotes = false, onlyKeyword = false,
    },
    postgres = {
        name = "postgres",
        stringQuotes = { ["'"] = true },
        identifierQuotes = { ['"'] = true },
        backslashEscapes = false, escapeStrings = true,
        hashComments = false, dashCommentNeedsSpace = false, executableComments = false,
        nestedComments = true, dollarQuotes = true, onlyKeyword = true,
    },
}

local BACKSLASH = 92

-- ─── Scanner ──────────────────────────────────────────────────────

--- Position of the closing quote of a quoted run opened at `start`, and whether it
--- is closed (the last character, `false`, when it never is). A doubled quote stays inside.
---@param sql string
---@param start integer position of the opening quote
---@param quote string
---@param backslash boolean
---@return integer finish
---@return boolean closed
local function quotedEnd(sql, start, quote, backslash)
    local i, n = start + 1, #sql
    while i <= n do
        local byte = string_byte(sql, i)
        if backslash and byte == BACKSLASH then
            i = i + 2
        elseif string_sub(sql, i, i) == quote then
            if string_sub(sql, i + 1, i + 1) ~= quote then return i, true end
            i = i + 2
        else
            i = i + 1
        end
    end
    return n, false
end

---@param sql string
---@param pos integer
---@return boolean
local function followsWordChar(sql, pos)
    return pos > 1 and string_find(string_sub(sql, pos - 1, pos - 1), "^[%w_$]") ~= nil
end

--- End of a block comment opened at `start`, and whether it is closed. A comment
--- that never closes runs to the end of the input (the server rejects the statement
--- anyway): one forward pass, so hostile input such as ("/*"):rep(n) stays linear.
---@param sql string
---@param start integer
---@param nested boolean
---@return integer finish
---@return boolean closed
local function blockCommentEnd(sql, start, nested)
    local depth, i = 1, start + 2
    local open, close = nil, nil
    while true do
        if close == nil or close < i then close = string_find(sql, "*/", i, true) end
        if not close then return #sql, false end
        if nested and (open == nil or open < i) then open = string_find(sql, "/*", i, true) or math.huge end
        if nested and open < close then
            depth, i = depth + 1, open + 2
        else
            depth, i = depth - 1, close + 2
            if depth == 0 then return close + 1, true end
        end
    end
end

--- End of the comment starting at `pos` and whether it is closed, or nil when no
--- comment starts there.
---@param sql string
---@param pos integer
---@param rules OrvexLexerRules
---@return integer|nil finish
---@return boolean|nil closed
local function commentAt(sql, pos, rules)
    local two = string_sub(sql, pos, pos + 1)
    if two == "/*" then
        if rules.executableComments and string_find(sql, "^/%*M?!", pos) then return nil end
        return blockCommentEnd(sql, pos, rules.nestedComments)
    end
    local isDash = two == "--" and (not rules.dashCommentNeedsSpace or string_find(sql, "^%-%-%s", pos))
    if isDash or (rules.hashComments and string_sub(two, 1, 1) == "#") then
        -- MySQL ends a line comment at \n only; PostgreSQL at \r or \n.
        return string_find(sql, rules.hashComments and "\n" or "[\r\n]", pos) or #sql, true
    end
    return nil
end

--- Kind, end and closure of the quoted run (string or identifier) starting at `pos`, if any.
---@param sql string
---@param pos integer
---@param rules OrvexLexerRules
---@return string|nil kind
---@return integer|nil finish
---@return boolean|nil closed
local function quotedAt(sql, pos, rules)
    local c = string_sub(sql, pos, pos)
    if rules.stringQuotes[c] then return "string", quotedEnd(sql, pos, c, rules.backslashEscapes) end
    if rules.identifierQuotes[c] then return "identifier", quotedEnd(sql, pos, c, false) end
    if rules.escapeStrings and (c == "E" or c == "e") and string_sub(sql, pos + 1, pos + 1) == "'"
        and not followsWordChar(sql, pos) then
        return "string", quotedEnd(sql, pos + 1, "'", true)
    end
    if rules.dollarQuotes and c == "$" and not followsWordChar(sql, pos) then
        local tag = string_match(sql, "^%$[%a_][%w_]*%$", pos) or string_match(sql, "^%$%$", pos)
        if tag then
            local _, close = string_find(sql, tag, pos + #tag, true)
            return "string", close or #sql, close ~= nil
        end
    end
    return nil, nil, nil
end

--- Splits `sql` into contiguous spans of code, strings, quoted identifiers and
--- comments. A string, identifier or block comment that never closes runs to the
--- end of the input and carries `unterminated = true`.
---@param sql string
---@param rules OrvexLexerRules
---@return OrvexLexerSpan[]
function Lexer.spans(sql, rules)
    local spans, n, codeStart, i = {}, #sql, 1, 1
    while i <= n do
        local kind, finish, closed = quotedAt(sql, i, rules)
        if not kind then
            finish, closed = commentAt(sql, i, rules)
            kind = finish and "comment"
        end
        if kind then
            if i > codeStart then spans[#spans + 1] = { kind = "code", from = codeStart, to = i - 1 } end
            spans[#spans + 1] = { kind = kind, from = i, to = finish, unterminated = (not closed) or nil }
            i, codeStart = finish + 1, finish + 1
        else
            i = i + 1
        end
    end
    if n >= codeStart then spans[#spans + 1] = { kind = "code", from = codeStart, to = n } end
    return spans
end

--- `sql` with strings and comments (and quoted identifiers unless kept) blanked
--- out: same length, so positions still match the original text.
---@param sql string
---@param rules OrvexLexerRules
---@param keepIdentifiers? boolean
---@return string
function Lexer.codeOnly(sql, rules, keepIdentifiers)
    return Lexer.codeOfSpans(sql, Lexer.spans(sql, rules), keepIdentifiers)
end

--- Lexer.codeOnly on spans already computed.
---@param sql string
---@param spans OrvexLexerSpan[]
---@param keepIdentifiers? boolean
---@return string
function Lexer.codeOfSpans(sql, spans, keepIdentifiers)
    local parts = {}
    for _, span in ipairs(spans) do
        local keep = span.kind == "code" or (keepIdentifiers and span.kind == "identifier")
        parts[#parts + 1] = keep and string_sub(sql, span.from, span.to) or string_rep(" ", span.to - span.from + 1)
    end
    return table_concat(parts)
end

--- Calls `visit(i, c)` for every code character outside parentheses (the
--- parentheses themselves are not visited).
---@param text string
---@param rules OrvexLexerRules
---@param visit fun(i: integer, c: string)
function Lexer.eachTopLevelChar(text, rules, visit)
    local depth = 0
    for _, span in ipairs(Lexer.spans(text, rules)) do
        if span.kind == "code" then
            for i = span.from, span.to do
                local c = string_sub(text, i, i)
                if c == "(" then
                    depth = depth + 1
                elseif c == ")" then
                    depth = depth - 1
                elseif depth == 0 then
                    visit(i, c)
                end
            end
        end
    end
end

--- Splits on the commas that are code and outside parentheses.
---@param list string
---@param rules OrvexLexerRules
---@return string[]
function Lexer.splitTopLevel(list, rules)
    local entries, start = {}, 1
    Lexer.eachTopLevelChar(list, rules, function(i, c)
        if c ~= "," then return end
        entries[#entries + 1] = string_sub(list, start, i - 1)
        start = i + 1
    end)
    entries[#entries + 1] = string_sub(list, start)
    return entries
end

-- ─── Statement verbs ──────────────────────────────────────────────

--- Statements that return rows. WITH is a read here; isReadStatement looks further.
local READ_VERBS = { SELECT = true, SHOW = true, DESCRIBE = true, DESC = true, EXPLAIN = true, WITH = true }
local CTE_STATEMENT_VERBS = { SELECT = true, UPDATE = true, DELETE = true, INSERT = true, REPLACE = true }

--- Position of the first keyword: after whitespace, comments and the parentheses
--- that open `(SELECT ...) UNION (SELECT ...)`.
---@param sql string
---@param rules OrvexLexerRules
---@return integer
function Lexer.statementStart(sql, rules)
    local pos = string_match(sql, "^[%s(]*()")
    local after = commentAt(sql, pos, rules)
    while after do
        pos = string_match(sql, "^[%s(]*()", after + 1)
        after = commentAt(sql, pos, rules)
    end
    return pos
end

--- First keyword of a statement, upper-cased, or nil.
---@param sql string
---@param rules OrvexLexerRules
---@return string|nil
function Lexer.sqlVerb(sql, rules)
    local verb = string_match(sql, "^(%a+)", Lexer.statementStart(sql, rules))
    return verb and string_upper(verb) or nil
end

---@param verb string|nil
---@return boolean
function Lexer.isReadVerb(verb)
    return READ_VERBS[verb] == true
end

--- Verb of the statement after the common table expressions of a WITH.
---@param sql string
---@param rules OrvexLexerRules
---@return string|nil
local function cteStatementVerb(sql, rules)
    local topLevel = {}
    Lexer.eachTopLevelChar(sql, rules, function(i, c) topLevel[i] = c end)
    for i = 1, #sql do topLevel[i] = topLevel[i] or " " end
    for word in string_upper(table_concat(topLevel)):gmatch("[%a_][%w_]*") do
        if CTE_STATEMENT_VERBS[word] then return word end
    end
    return nil
end

--- Whether a statement returns rows: CALL is a read, WITH takes the verb of the
--- statement after its CTEs.
---@param sql string
---@param rules OrvexLexerRules
---@return boolean
function Lexer.isReadStatement(sql, rules)
    local verb = Lexer.sqlVerb(sql, rules)
    if verb == "CALL" then return true end
    if verb == "WITH" then verb = cteStatementVerb(sql, rules) or verb end
    return Lexer.isReadVerb(verb)
end

-- ─── Column lists ─────────────────────────────────────────────────

--- Bare words that are SQL literals or niladic functions, not columns.
local SQL_BARE_KEYWORDS = {
    NULL = true, TRUE = true, FALSE = true, DEFAULT = true,
    CURRENT_DATE = true, CURRENT_TIME = true, CURRENT_TIMESTAMP = true,
    CURRENT_USER = true, LOCALTIME = true, LOCALTIMESTAMP = true,
}

---@param column string
---@return boolean
local function isPlainColumn(column)
    if column == "*" then return true end
    if SQL_BARE_KEYWORDS[string_upper(column)] then return false end
    return string_match(column, "^[%a_][%w_]*$") ~= nil
        or string_match(column, "^[%a_][%w_]*%.[%a_][%w_]*$") ~= nil
        or string_match(column, "^[%a_][%w_]*%.%*$") ~= nil
end

--- Quotes every plain identifier of a comma-separated column list with `quoteId`
--- and keeps any other entry (expression, alias, function, literal) verbatim.
---@param columns string
---@param rules OrvexLexerRules
---@param quoteId fun(name: string): string
---@return string
function Lexer.quoteColumnList(columns, rules, quoteId)
    local out = {}
    for i, entry in ipairs(Lexer.splitTopLevel(columns, rules)) do
        local column = string_match(entry, "^%s*(.-)%s*$")
        out[i] = isPlainColumn(column) and quoteId(column) or column
    end
    return table_concat(out, ", ")
end

--- The most a single column-list cache holds before it is cleared wholesale.
Lexer.COLUMN_LIST_CACHE_MAX = 512

--- A cache for quoteColumnListCached, owned by one dialect family.
---@return { map: table<string, string>, n: integer }
function Lexer.newColumnListCache()
    return { map = {}, n = 0 }
end

--- Memoized Lexer.quoteColumnList, keyed by the column-list string. Pure in
--- (columns, rules, quoteId), and a dialect's rules and quoteId are fixed, so
--- the column-list string is a complete key: `cache` must come from
--- newColumnListCache and be shared only by calls of a single dialect family.
--- Past COLUMN_LIST_CACHE_MAX entries the cache is cleared wholesale, which
--- bounds memory without LRU tracking for what is, in practice, a small stable
--- set (model column lists and `select` / `include` shapes). Only successful
--- results are stored, so a throwing input keeps throwing.
---@param cache { map: table<string, string>, n: integer }
---@param columns string
---@param rules OrvexLexerRules
---@param quoteId fun(name: string): string
---@return string
function Lexer.quoteColumnListCached(cache, columns, rules, quoteId)
    if type(columns) ~= "string" then
        return Lexer.quoteColumnList(columns, rules, quoteId)
    end
    local hit = cache.map[columns]
    if hit ~= nil then return hit end
    local result = Lexer.quoteColumnList(columns, rules, quoteId)
    if cache.n >= Lexer.COLUMN_LIST_CACHE_MAX then
        cache.map = {}
        cache.n = 0
    end
    cache.map[columns] = result
    cache.n = cache.n + 1
    return result
end

-- ─── String lists ─────────────────────────────────────────────────

local MYSQL_ESCAPES = { ["0"] = "\0", b = "\b", n = "\n", r = "\r", t = "\t", Z = "\26" }

---@param body string inside of the quotes
---@param backslash boolean
---@return string
local function unquote(body, backslash)
    body = body:gsub("''", "'")
    if not backslash then return body end
    return (body:gsub("\\(.)", function(c) return MYSQL_ESCAPES[c] or c end))
end

--- Values of the string literals of `text`, in order: ENUM('a','b') or CHECK (c IN ('a')).
---@param text string
---@param rules OrvexLexerRules
---@return string[]
function Lexer.stringList(text, rules)
    local values = {}
    for _, span in ipairs(Lexer.spans(text, rules)) do
        local literal = string_sub(text, span.from, span.to)
        local escaped = rules.backslashEscapes or string_find(literal, "^[Ee]'") ~= nil
        local body = string_match(literal, "^[Ee]?'(.*)'$")
        if span.kind == "string" and body then values[#values + 1] = unquote(body, escaped) end
    end
    return values
end

OrvexSqlLexer = Lexer
return Lexer
