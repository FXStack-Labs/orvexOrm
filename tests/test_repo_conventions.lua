-- tests/test_repo_conventions.lua
-- The repository conventions a reviewer would otherwise have to remember: the path header
-- of every Lua file, the manifest listing every library module, the `OrvexX = X; return X`
-- footer of those modules, the harness of new suites, the README parity between English and
-- French, and the `set` (never `setr`/`sets`) of the connection string in the docs.
-- Run: sh scripts/lua-tests.sh tests/test_repo_conventions.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local T = require("tests.support.harness")

local RUN_FROM_ROOT = "run the suite from the repository root"
-- Same exclusions as .luacheckrc: the CI Lua setup actions create .lua, .lua-build and .luarocks.
local PRUNED = "-path ./.git -o -path '*/node_modules' -o -path ./docs/build -o -path ./docs/.docusaurus"
    .. " -o -path ./.lua -o -path ./.lua-build -o -path ./.luarocks -o -path ./release -o -path ./.claude"

local function readFile(path)
    local file = io.open(path, "rb")
    if not file then error(("cannot read %s: %s"):format(path, RUN_FROM_ROOT), 0) end
    local text = file:read("a")
    file:close()
    return text
end

--- Paths (without the leading ./) that `find . <expression>` returns, sorted.
local function find(expression)
    local pipe = assert(io.popen(("find . \\( %s \\) -prune -o -type f %s -print 2>/dev/null"):format(PRUNED, expression)))
    local paths = {}
    for line in pipe:lines() do paths[#paths + 1] = line:gsub("^%./", "") end
    pipe:close()
    table.sort(paths)
    return paths
end

local function lines(text)
    local out = {}
    for line in (text .. "\n"):gmatch("([^\n]*)\n") do out[#out + 1] = line end
    return out
end

local function lastNonBlank(text, count)
    local out, all = {}, lines(text)
    for i = #all, 1, -1 do
        if all[i]:match("%S") then table.insert(out, 1, all[i]) end
        if #out == count then break end
    end
    return out
end

local function toSet(list)
    local set = {}
    for _, value in ipairs(list) do set[value] = true end
    return set
end

local manifest = readFile("fxmanifest.lua")
local manifestScripts = {}
for path in manifest:gmatch("'([%w_/%.%-]+%.lua)'") do manifestScripts[#manifestScripts + 1] = path end

-- ─── Path header ───

T.section("every Lua file starts with its path")

-- fxmanifest.lua is read by FXServer; *.d.lua must start with ---@meta for LuaLS.
local NO_HEADER = { ["fxmanifest.lua"] = true }
local luaFiles = find("-name '*.lua'")
T.check(#luaFiles > 50, "found the Lua files (" .. #luaFiles .. ")")
for _, path in ipairs(luaFiles) do
    if not NO_HEADER[path] and not path:match("%.d%.lua$") then
        local first = readFile(path):match("^[^\n]*")
        T.eq(first, "-- " .. path, path .. ": first line is its path")
    end
end

-- ─── Manifest ───

T.section("fxmanifest.lua loads every library module")

-- lib/import.lua is included by consumer resources, never by orvexorm itself.
local NOT_LOADED = { ["lib/import.lua"] = true }
local listed = toSet(manifestScripts)
for _, folder in ipairs({ "core", "database", "utils", "lib" }) do
    for _, path in ipairs(find(("-path './%s/*' -name '*.lua'"):format(folder))) do
        if not NOT_LOADED[path] and not path:match("%.d%.lua$") then
            T.check(listed[path], path .. " is listed in fxmanifest.lua (add it in load order)")
        end
    end
end

-- ─── Module footer ───

T.section("library modules end with OrvexX = X; return X")

for _, path in ipairs(manifestScripts) do
    if path:match("^core/") or path:match("^database/") or path:match("^utils/") then
        local tail = lastNonBlank(readFile(path), 2)
        local global, value = (tail[1] or ""):match("^(Orvex[%w_]+) = ([%w_]+)$")
        local returned = (tail[2] or ""):match("^return ([%w_]+)$")
        T.check(global ~= nil and value == returned,
            ("%s ends with `OrvexX = X` then `return X` (found %q / %q)"):format(path, tail[1] or "", tail[2] or ""))
    end
end

-- ─── Suites ───

T.section("suites use the harness and end with T.finish()")

-- Suites written before tests/support/harness.lua. The list may only shrink: a suite moved
-- to the harness must leave it, and no new suite may join it.
local LEGACY = toSet({
    "tests/test_cache.lua", "tests/test_core_builder.lua", "tests/test_core_conventions.lua",
    "tests/test_core_import.lua", "tests/test_core_model_instance.lua", "tests/test_core_model_relations.lua",
    "tests/test_errors.lua", "tests/test_fivem_globals.lua", "tests/test_migration.lua", "tests/test_studio.lua",
})
for _, path in ipairs(find("-path './tests/test_*.lua'")) do
    local text = readFile(path)
    local usesHarness = text:find('require("tests.support.harness")', 1, true) ~= nil
        and lastNonBlank(text, 1)[1] == "T.finish()"
    if LEGACY[path] then
        T.check(not usesHarness, path .. " now uses the harness: remove it from LEGACY")
    else
        T.check(usesHarness, path .. ' requires "tests.support.harness" and ends with T.finish()')
    end
end

-- ─── README parity ───

T.section("README.md and README.fr.md have the same structure")

local function outline(text)
    local counts = { h2 = 0, h3 = 0, fences = 0 }
    local inFence = false
    for _, line in ipairs(lines(text)) do
        if line:match("^```") then
            counts.fences = counts.fences + 1
            inFence = not inFence
        elseif not inFence and line:match("^## ") then
            counts.h2 = counts.h2 + 1
        elseif not inFence and line:match("^### ") then
            counts.h3 = counts.h3 + 1
        end
    end
    return counts
end
local english, french = outline(readFile("README.md")), outline(readFile("README.fr.md"))
for _, key in ipairs({ "h2", "h3", "fences" }) do
    T.eq(french[key], english[key], "README.fr.md has as many " .. key .. " as README.md")
end

-- ─── Connection string ───

T.section("the docs set the connection string with set, never setr/sets")

-- setr and sets replicate the convar to every client: the password would leak.
local docs = { "README.md", "README.fr.md" }
for _, path in ipairs(find("\\( -path './docs/docs/*' -o -path './docs/i18n/*/current/*' \\) -name '*.md*'")) do
    docs[#docs + 1] = path
end
T.check(#docs > 20, "found the docs pages (" .. #docs .. ")")
for _, path in ipairs(docs) do
    local text = readFile(path)
    T.check(not text:find("set[rs]%s+\"?orvex_connection_string") and not text:find("set[rs]%s+\"?mysql_connection_string"),
        path .. " never uses setr/sets for the connection string")
end

T.finish()
