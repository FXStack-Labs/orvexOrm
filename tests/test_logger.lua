-- tests/test_logger.lua
-- Structured logger: one JSON line per event, safe to print on the FiveM console.
-- Run: sh scripts/lua-tests.sh tests/test_logger.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local T = require("tests.support.harness")

local function contains(haystack, needle)
    return haystack:find(needle, 1, true) ~= nil
end

--- `T.check` that shows the emitted line when it fails.
local function checkLine(condition, message, emitted)
    if not T.check(condition, message) then print("    line: " .. emitted) end
end

local Logger = require("utils.logger")

local lines = {}
Logger.setSink(function(line) lines[#lines + 1] = line end)

--- Logs `message` (and `context`) at warn level and returns the emitted line.
local function logLine(message, context)
    lines = {}
    Logger.warn(message, context)
    return lines[1] or ""
end

T.section("logger: debug mode, isEnabled agrees with the query lines")
for _, case in ipairs({
    { value = true, on = true }, { value = 1, on = true }, { value = "false", on = true },
    { value = false, on = false }, { value = nil, on = false },
}) do
    lines = {}
    Logger.setEnabled(case.value)
    Logger.query("SELECT 1", {})
    local label = ("setEnabled(%s)"):format(type(case.value) == "string" and ('"' .. case.value .. '"') or tostring(case.value))
    T.eq(Logger.isEnabled(), case.on, label .. ": isEnabled follows the Lua truth of the value")
    T.eq(#lines, case.on and 1 or 0, label .. ": the query lines follow the same rule")
end
Logger.setEnabled(false)

T.section("logger: orvex_debug convar, read at most once a second, wins when set")

-- FiveM doubles: the convar, the resource name, and a second that only the test advances.
local debugConvars, convarReads = {}, 0
local realTime = os.time
local seconds = 1000
---@diagnostic disable-next-line: duplicate-set-field
os.time = function() return seconds end -- luacheck: ignore 122
_G.GetConvar = function(name, default)
    convarReads = convarReads + 1
    return debugConvars[name] or default
end
_G.GetCurrentResourceName = function() return "my_shop" end

--- Sets orvex_debug and lets a second pass, so the logger reads it again.
local function setDebugConvar(value)
    debugConvars.orvex_debug = value
    seconds = seconds + 1
end

--- Whether a query line is printed, and whether isEnabled says the same.
local function debugOn()
    lines = {}
    Logger.query("SELECT 1", { "s3ntinel-param" })
    local printed = #lines == 1
    T.eq(Logger.isEnabled(), printed, "isEnabled agrees with the query lines")
    return printed
end

setDebugConvar(nil)
Logger.setEnabled(true)
T.eq(debugOn(), true, "convar unset: ORM.debug(true) decides")
Logger.setEnabled(false)
T.eq(debugOn(), false, "convar unset: ORM.debug(false) decides")
setDebugConvar("  ")
Logger.setEnabled(true)
T.eq(debugOn(), true, "convar blank: the code decides")

for _, case in ipairs({
    { value = "true", code = false, on = true }, { value = "TRUE", code = false, on = true },
    { value = "1", code = false, on = true }, { value = " true ", code = false, on = true },
    { value = "false", code = true, on = false }, { value = "0", code = true, on = false },
    { value = "my_shop", code = false, on = true }, { value = "esx_core, my_shop", code = false, on = true },
    { value = "esx_core,,ox_inventory", code = true, on = false }, { value = "my_shop_extra", code = false, on = false },
    { value = "My_Shop", code = false, on = false },
}) do
    setDebugConvar(case.value)
    Logger.setEnabled(case.code)
    T.eq(debugOn(), case.on, ('orvex_debug "%s" wins over ORM.debug(%s)'):format(case.value, tostring(case.code)))
end

setDebugConvar("my_shop")
lines = {}
Logger.info("ORM.ready: something")
T.eq(#lines, 1, "Logger.info follows the convar too")
lines = {}
Logger.query("SELECT ?", { "s3ntinel-param" })
T.check(not contains(lines[1] or "", "s3ntinel-param"), "a query line never carries a param value")

setDebugConvar("true")
debugOn()
local readsBefore = convarReads
debugConvars.orvex_debug = "false"
for _ = 1, 50 do Logger.query("SELECT 1", {}) end
T.eq(Logger.isEnabled(), true, "a change applies at the next second, not before")
T.eq(convarReads, readsBefore, "the convar is not read again within the same second")
seconds = seconds + 1
T.eq(Logger.isEnabled(), false, "the next second reads the new value")
T.eq(convarReads, readsBefore + 1, "one read for the new second")

setDebugConvar("my_shop")
_G.GetCurrentResourceName = nil
seconds = seconds + 1
Logger.setEnabled(true)
T.eq(Logger.isEnabled(), false, "a list outside FiveM (no resource name) matches no resource")

_G.GetConvar = nil
seconds = seconds + 1
T.eq(Logger.isEnabled(), true, "without GetConvar (outside FiveM), the code decides")

Logger.setEnabled(false)
os.time = realTime -- luacheck: ignore 122
lines = {}

T.section("logger: control characters")

local line = logLine("before\27[31mafter")
checkLine(not contains(line, "\27"), "raw ESC never reaches the console", line)
checkLine(contains(line, "before\\u001b[31mafter"), "ESC is written as \\u001b", line)

line = logLine("nul\0byte")
checkLine(contains(line, "nul\\u0000byte"), "NUL is written as \\u0000", line)

line = logLine("bell\7del\127end")
checkLine(contains(line, "bell\\u0007del\\u007fend"), "BEL and DEL are written as \\u00XX", line)

line = logLine("a\nb\rc\td")
checkLine(contains(line, "a\\nb\\rc\\td"), "LF, CR and TAB keep their short escapes", line)

line = logLine('say "hi" \\ bye')
checkLine(contains(line, 'say \\"hi\\" \\\\ bye'), "quote and backslash stay escaped", line)

local everyControl = {}
for byte = 0, 31 do everyControl[#everyControl + 1] = string.char(byte) end
everyControl[#everyControl + 1] = "\127"
line = logLine(table.concat(everyControl), { [table.concat(everyControl)] = table.concat(everyControl) })
checkLine(not line:find("%c"), "the emitted line holds no control character", line)

T.section("logger: FiveM colour codes")

line = logLine("^1red^7 normal ^0")
checkLine(not line:find("%^%d"), "no ^0-^9 colour code reaches the console", line)
checkLine(contains(line, "\\u005e1red\\u005e7 normal \\u005e0"), "the caret of a colour code is escaped", line)

line = logLine("2^8 and a^b")
checkLine(not line:find("%^%d"), "a caret followed by a digit is escaped anywhere", line)
checkLine(contains(line, "a^b"), "a caret not followed by a digit is kept", line)

line = logLine("static", { ["^2key"] = "^3value" })
checkLine(not line:find("%^%d"), "context keys and values are escaped too", line)

T.section("logger: sanitize still applies")

line = logLine("connect", { password = "hunter2", note = "Bearer abc.def" })
checkLine(not contains(line, "hunter2"), "sensitive keys are redacted", line)
checkLine(contains(line, '"password":"[REDACTED]"'), "redaction marker is kept", line)
checkLine(contains(line, "Bearer [REDACTED]"), "bearer tokens inside strings are redacted", line)

T.section("logger: connection strings are masked (2.0 J1)")

local function sanitized(text)
    return Logger.sanitize(text)
end

local SECRET = "S3ntinel-Pa55"
local masked = {
    "mysql://root:" .. SECRET .. "@localhost/es",
    "mariadb://root:" .. SECRET .. "@db.lan:3307/qb",
    "postgres://app:" .. SECRET .. "@pg.example.com/game",
    "postgresql://app:" .. SECRET .. "@pg.example.com/game?sslmode=verify-full",
    "MySQL://root:" .. SECRET .. "@localhost/es",
    "mysql://root:p@" .. SECRET .. "@localhost/es",
    "user=root;password=" .. SECRET .. ";host=localhost",
    "user=root;pwd=" .. SECRET .. ";host=localhost",
    "user=root;Pass=" .. SECRET .. ";host=localhost",
    "user=root; PWD = " .. SECRET .. " ;host=localhost",
    "mysql://root@localhost/es?password=" .. SECRET .. "&ssl=true",
    "connect failed for mysql://root:" .. SECRET .. "@10.0.0.5/es (timeout)",
    -- Any spelling of the key: the driver and oxmysql both read keys without regard to case.
    "user=root;PASSWORD=" .. SECRET .. ";host=h",
    "Server=h;Uid=root;PassWord=" .. SECRET,
    "user=root;PWD=" .. SECRET .. ";host=h",
    "user=root;PASS=" .. SECRET .. ";host=h",
    -- Passwords holding spaces or quotes, and a URL with an empty user.
    'user=root;password="' .. SECRET .. ' 7";host=h',
    "user=root;password='" .. SECRET .. " 7';host=h",
    "mysql://:" .. SECRET .. "@h/db",
}
for _, text in ipairs(masked) do
    local clean = sanitized(text)
    T.check(not contains(clean, SECRET), "masks the password in " .. clean)
    T.check(contains(clean, "[REDACTED]"), "leaves a redaction marker in " .. clean)
end

-- The whole password is masked, not only its first word.
local SPACED = "my S3cret-Tail"
local spacedCases = {
    "mysql://root:" .. SPACED .. "@host/db",
    "password = " .. SPACED .. ";host=h",
    "user=root;pwd=" .. SPACED .. ";host=h",
    'password="' .. SPACED .. '";host=h',
    "mysql://root@h/db?password=" .. SPACED .. "&ssl=true",
}
for _, text in ipairs(spacedCases) do
    local clean = sanitized(text)
    T.check(not contains(clean, "S3cret-Tail"), "masks every word of a spaced password in " .. clean)
end
T.check(contains(sanitized('password="a;b";host=h'), ";host=h"), "a quoted password ends at its closing quote")
T.check(not contains(sanitized('password="a;S3cret";host=h'), "S3cret"), "a ';' inside quotes stays masked")

T.check(sanitized("mysql://root@localhost/es") == "mysql://root@localhost/es", "a URL without password is kept")
T.check(contains(sanitized("postgres://app:x@h/db"), "postgres://app:[REDACTED]@h/db"), "user and host stay readable")
T.check(sanitized("bypass=1;compass=north") == "bypass=1;compass=north", "words ending in pass are not masked")
T.check(contains(sanitized("user=root;pwd=x;host=h"), ";host=h"), "the key after the password is kept")
T.check(contains(sanitized("user=root;PASSWORD=x;host=h"), ";host=h"), "the key after an upper-case password is kept")
T.check(contains(sanitized("mysql://root:x@h/db?ssl=true&pwd=y&a=b"), "&a=b"), "the query after pwd= is kept")

T.section("logger: bearer tokens, token query params and JSON passwords")

local TOKEN_SECRET = "Tk9pZQ"
for _, text in ipairs({
    "Authorization: Bearer " .. TOKEN_SECRET .. "+ab/cd==",
    "Authorization: Bearer ab+" .. TOKEN_SECRET .. "/cd==",
    "Authorization: BEARER " .. TOKEN_SECRET,
    "authorization: bearer " .. TOKEN_SECRET,
    "Bearer a.b-c_d~e+f/" .. TOKEN_SECRET .. "==",
}) do
    local clean = sanitized(text)
    T.check(not contains(clean, TOKEN_SECRET), "masks the whole bearer token (RFC 6750 b64token) in " .. clean)
    T.check(not contains(clean, "=="), "masks the padding of the token in " .. clean)
end
T.eq(sanitized("Bearer abc def"), "Bearer [REDACTED] def", "the bearer mask stops at the token's end")
for _, text in ipairs({
    "GET /cb?access_token=" .. TOKEN_SECRET .. "&b=1",
    "GET /cb?a=1&Refresh_Token=" .. TOKEN_SECRET,
    "GET /cb?TOKEN=" .. TOKEN_SECRET,
}) do
    local clean = sanitized(text)
    T.check(not contains(clean, TOKEN_SECRET), "masks the token query param in " .. clean)
end
T.check(contains(sanitized("GET /cb?access_token=x&b=1"), "&b=1"), "the params after a token are kept")
for _, text in ipairs({
    '{"password":"' .. TOKEN_SECRET .. '","user":"a"}',
    '{"Password" : "' .. TOKEN_SECRET .. '"}',
    "{'password': '" .. TOKEN_SECRET .. " 7'}",
}) do
    local clean = sanitized(text)
    T.check(not contains(clean, TOKEN_SECRET), "masks the quoted password value of " .. clean)
end
T.eq(sanitized('{"password":"x","user":"a"}'), '{"password":[REDACTED],"user":"a"}',
    "the keys after a JSON password are kept")
T.eq(sanitized('UPDATE "users" SET "password" = ?, "name" = ? WHERE "id" = ?'),
    'UPDATE "users" SET "password" = ?, "name" = ? WHERE "id" = ?',
    "a quoted password column in generated SQL is not taken for a JSON key")
T.eq(sanitized('SELECT "password"::text FROM t'), 'SELECT "password"::text FROM t',
    "a PostgreSQL cast of a password column is kept")

T.section("logger: credential literals of raw SQL and DDL (2.0 J12 review)")

local DDL_SECRET = "TopSecret1"
local credentialDdl = {
    "ALTER USER app IDENTIFIED BY '" .. DDL_SECRET .. "'",
    "CREATE USER 'app'@'%' IDENTIFIED BY \"" .. DDL_SECRET .. "\"",
    "create user app identified with caching_sha2_password by '" .. DDL_SECRET .. "'",
    "ALTER USER app IDENTIFIED WITH mysql_native_password BY '" .. DDL_SECRET .. "' REQUIRE SSL",
    "CREATE ROLE app LOGIN PASSWORD '" .. DDL_SECRET .. "'",
    "ALTER ROLE app WITH password  '" .. DDL_SECRET .. "' VALID UNTIL 'infinity'",
    "SET PASSWORD FOR app = PASSWORD('" .. DDL_SECRET .. "')",
    "SELECT PASSWORD ( '" .. DDL_SECRET .. "' )",
}
for _, text in ipairs(credentialDdl) do
    local clean = sanitized(text)
    T.check(not contains(clean, DDL_SECRET), "masks the literal of " .. clean)
    T.check(contains(clean, "[REDACTED]"), "leaves a redaction marker in " .. clean)
end
T.check(contains(sanitized("ALTER USER app IDENTIFIED BY 'x' REQUIRE SSL"), " REQUIRE SSL"),
    "the SQL after the masked literal is kept")
T.check(sanitized("SELECT password FROM users WHERE id = ?") == "SELECT password FROM users WHERE id = ?",
    "a password column without a literal is kept")
line = logLine("slow", { sql = "CREATE ROLE app LOGIN PASSWORD '" .. DDL_SECRET .. "'" })
checkLine(not contains(line, DDL_SECRET), "a logged context never carries the literal", line)

T.section("logger: excerpt")

local excerpt = Logger.excerpt("ALTER USER app IDENTIFIED BY '" .. DDL_SECRET .. "'")
T.check(not contains(excerpt, DDL_SECRET), "the excerpt masks a credential literal: " .. excerpt)
excerpt = Logger.excerpt(string.rep("x", 60) .. " IDENTIFIED BY '" .. DDL_SECRET .. "'")
T.check(not contains(excerpt, DDL_SECRET:sub(1, 3)), "masked before the cut, so no prefix of it is left: " .. excerpt)

local accented = string.rep("a", 79) .. "\u{e9}" .. "tail"
excerpt = Logger.excerpt(accented)
T.check(utf8.len(excerpt) ~= nil, "a multibyte character at the cut is not split")
T.eq(excerpt, string.rep("a", 79) .. "\u{e9}...", "the excerpt keeps 80 characters, not 80 bytes")
T.eq(Logger.excerpt(string.rep("\u{e9}", 80)), string.rep("\u{e9}", 80), "80 multibyte characters are not cut")
T.eq(Logger.excerpt(string.rep("a", 80) .. "\255"), string.rep("a", 80) .. "...", "invalid UTF-8 falls back to bytes")
T.eq(Logger.excerpt(string.rep("a", 400), 300), string.rep("a", 300) .. "...", "a longer excerpt keeps the length asked for")
excerpt = Logger.excerpt(string.rep("x", 290) .. " IDENTIFIED BY '" .. DDL_SECRET .. "'", 300)
T.check(not contains(excerpt, DDL_SECRET:sub(1, 3)), "a longer excerpt is masked before its cut too: " .. excerpt)
lines = {}
Logger.slowQuery(accented, 300, 200)
T.check(utf8.len(lines[1] or "") ~= nil, "the slow query line is valid UTF-8")

T.section("logger: bounded cost on hostile strings (S2)")
-- n / 2n ratio instead of a CPU budget (A-13): a slow runner changes the times, not the ratio.
local Scaling = require("tests.support.scaling")
local function linearCost(label, prepare, run, n)
    local ok, detail = Scaling.check(prepare, run, n)
    T.check(ok, label .. " grows linearly: " .. detail)
end
local sanitize = function(text) Logger.sanitize(text) end
linearCost("sanitizing 32 to 64 KB of letters", function(n, call) return ("A"):rep(n) .. call end, sanitize, 32768)
linearCost("sanitizing 32 to 64 KB of 'a://b:'", function(n, call) return ("a://b:"):rep(n) .. call end, sanitize, 5462)
linearCost("schemes without a letter ('1://')", function(n, call) return ("1://"):rep(n) .. call end, sanitize, 8192)
linearCost("letter-free schemes then a letter at the end", function(n, call) return ("1://"):rep(n) .. "a" .. call end,
    sanitize, 8192)
linearCost("a single '@' at the end", function(n, call) return ("a://b:"):rep(n) .. call .. "@" end, sanitize, 5000)
linearCost("logging a long cause", function(n, call) return ("A"):rep(n) .. call end,
    function(cause) logLine("boom", { cause = cause }) end, 32768)
local letters = ("A"):rep(65536)
local longLine = logLine("boom", { cause = letters })
T.check(#longLine < 8192, "a logged string is cut to a fixed length")
T.check(contains(longLine, "AAAA..."), "a cut string ends with '...'")
local hidden = ("x"):rep(5000) .. " mysql://root:" .. SECRET .. "@h/db"
T.check(not contains(logLine("boom", { cause = hidden }), SECRET), "a password beyond the cut is masked before cutting")
T.check(sanitized("a://b: x mysql://root:" .. SECRET .. "@h/db") == "a://b:[REDACTED]@h/db",
    "the first scheme of a line still masks through its last '@'")
T.check(sanitized("1://x:y@h") == "1://x:y@h", "a scheme must start with a letter")
T.check(sanitized("9a+b://u:" .. SECRET .. "@h") == "9a+b://u:[REDACTED]@h", "the scheme starts at its first letter")
T.check(sanitized("x://u:" .. SECRET .. "\nmysql://r@h") == "x://u:" .. SECRET .. "\nmysql://r@h",
    "the mask stops at the line break")

T.section("logger: other spellings of a credential literal")

for _, text in ipairs({
    "SET PASSWORD FOR 'app'@'%' = '" .. DDL_SECRET .. "'",
    "set password for app = \"" .. DDL_SECRET .. "\"",
    "SET PASSWORD FOR 'my app'@'%' = '" .. DDL_SECRET .. "' REPLACE 'x'",
    "ALTER USER app IDENTIFIED BY 'x' REPLACE '" .. DDL_SECRET .. "'",
    "ALTER ROLE app PASSWORD E'" .. DDL_SECRET .. "'",
    "ALTER ROLE app PASSWORD e'a\\'" .. DDL_SECRET .. "'",
    "ALTER USER app IDENTIFIED BY 'a''" .. DDL_SECRET .. "'",
}) do
    local clean = sanitized(text)
    T.check(not contains(clean, DDL_SECRET), "masks the literal of " .. clean)
    T.check(contains(clean, "[REDACTED]"), "leaves a redaction marker in " .. clean)
end
T.check(contains(sanitized("ALTER USER app IDENTIFIED BY 'a''b' REQUIRE SSL"), " REQUIRE SSL"),
    "the SQL after a literal with a doubled quote is kept")
local repeated = ("set password for "):rep(20000)
local startedAt = os.clock()
sanitized(repeated)
T.check(os.clock() - startedAt < 1, "repeated SET PASSWORD FOR without a value stays linear")

T.finish()
