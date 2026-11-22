-- tests/tools/sql_corpus.lua
-- Writes the SQL corpus of every suite (plan 2.0 §6.3): each suite runs with
-- tests/support/sql_corpus.lua, which records the statements its adapters send, one JSON
-- line each, then runs again with its adapters forced to PostgreSQL (the MySQL assertions
-- fail there, only the statements are kept). driver/tests/integration/corpus.test.ts
-- replays the file on the real servers.
-- Run (from the repository root):
--   lua tests/tools/sql_corpus.lua [output]     default output: tests/.sql_corpus.jsonl
-- then, in driver/: ORVEX_SQL_CORPUS=../tests/.sql_corpus.jsonl bun test tests/integration/corpus.test.ts

local HOOK = "tests/support/sql_corpus.lua"
local output = arg[1] or "tests/.sql_corpus.jsonl"

---@return string[]
local function suites()
    local list = {}
    local pipe = assert(io.popen("ls tests/test_*.lua"))
    for path in pipe:lines() do list[#list + 1] = path end
    pipe:close()
    table.sort(list)
    return list
end

os.remove(output)
local failed = {}
for _, suite in ipairs(suites()) do
    local command = ("LUA_INIT_5_4=@%s ORVEX_SQL_CORPUS=%s ORVEX_SQL_CORPUS_SUITE=%s lua %s >/dev/null 2>&1")
        :format(HOOK, output, suite, suite)
    if not os.execute(command) then failed[#failed + 1] = suite end
    os.execute("ORVEX_SQL_CORPUS_DIALECT=postgres " .. command)
end

local lines = 0
local file = io.open(output, "rb")
if file then
    for _ in file:lines() do lines = lines + 1 end
    file:close()
end
print(("%d statements written to %s"):format(lines, output))
if #failed > 0 then
    print("suites that failed while recording: " .. table.concat(failed, ", "))
    os.exit(1)
end
