-- tests/test_toolchain_versions.lua
-- One source per toolchain version (A-25, A-26): the CI and the local scripts must run the
-- same Bun, Node and Lua. Bun: packageManager of driver/package.json, read by every setup-bun
-- step. Node: driver/.node-version, read by setup-node. Lua: the exact luaVersion of the
-- workflows. The local images (driver/tests/docker/compose.yml, profile "tools", and the base
-- image of scripts/luacheck/Dockerfile) are pinned by digest and must carry the same versions,
-- whatever Dependabot bumps first.
-- Run: sh scripts/lua-tests.sh tests/test_toolchain_versions.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local T = require("tests.support.harness")
local JSON = require("tests.support.json")

local RUN_FROM_ROOT = "run the suite from the repository root"
local WORKFLOWS = {
    "test.yml", "driver.yml", "driver-nightly.yml", "docs-check.yml", "deploy-docs.yml", "release.yml",
    "dependabot-auto-merge.yml", "commits.yml",
}
local COMPOSE = "driver/tests/docker/compose.yml"
local DIGEST = "@sha256:%x+$"

local function readFile(path)
    local file = io.open(path, "rb")
    if not file then error(("cannot read %s: %s"):format(path, RUN_FROM_ROOT), 0) end
    local text = file:read("a")
    file:close()
    return text
end

--- The image of a service of compose.yml (two-space indented service names).
local function composeImage(compose, service)
    local inside = false
    for line in (compose .. "\n"):gmatch("([^\n]*)\n") do
        if line == "  " .. service .. ":" then
            inside = true
        elseif inside and line:match("^  %S") then
            return nil
        elseif inside then
            local image = line:match("^%s+image:%s*(%S+)")
            if image then return image end
        end
    end
    return nil
end

local function each(text, pattern)
    local found = {}
    for value in text:gmatch(pattern) do found[#found + 1] = value end
    return found
end

local compose = readFile(COMPOSE)
local driverPackage = JSON.decode(readFile("driver/package.json"))
local docsPackage = JSON.decode(readFile("docs/package.json"))

-- ─── Bun ───

T.section("Bun: packageManager of driver/package.json")

local bunVersion = tostring(driverPackage.packageManager):match("^bun@(%d+%.%d+%.%d+)$")
T.check(bunVersion ~= nil, "driver/package.json pins an exact Bun: " .. tostring(driverPackage.packageManager))
T.eq(docsPackage.packageManager, driverPackage.packageManager, "docs/package.json pins the same Bun")
T.eq(docsPackage.engines and docsPackage.engines.bun, ">=" .. tostring(bunVersion),
    "docs/package.json engines.bun starts at that Bun")

local bunImage = composeImage(compose, "bun") or ""
T.eq(bunImage:match("^oven/bun:([%d%.]+)@"), bunVersion, "the local Bun image is that Bun: " .. bunImage)
T.check(bunImage:match(DIGEST) ~= nil, "the local Bun image is pinned by digest")

for _, name in ipairs(WORKFLOWS) do
    local workflow = readFile(".github/workflows/" .. name)
    T.eq(#each(workflow, "bun%-version:"), 0, name .. ": no literal bun-version")
    local setups = #each(workflow, "uses: oven%-sh/setup%-bun@")
    local fromFile = #each(workflow, "bun%-version%-file: driver/package.json")
    T.eq(fromFile, setups, ("%s: its %d setup-bun step(s) read driver/package.json"):format(name, setups))
end

-- ─── Node ───

T.section("Node: driver/.node-version")

local nodeVersion = readFile("driver/.node-version"):match("^(%d+%.%d+%.%d+)%s*$")
T.check(nodeVersion ~= nil, "driver/.node-version holds an exact version: " .. tostring(nodeVersion))
T.eq(nodeVersion and nodeVersion:match("^%d+"), "22", "Node 22, the runtime of FXServer")
local nodeImage = composeImage(compose, "node22") or ""
T.eq(nodeImage:match("^node:([%d%.]+)%-alpine@"), nodeVersion, "the local Node image is that Node: " .. nodeImage)
T.check(nodeImage:match(DIGEST) ~= nil, "the local Node image is pinned by digest")
for _, name in ipairs(WORKFLOWS) do
    local workflow = readFile(".github/workflows/" .. name)
    T.eq(#each(workflow, "node%-version:"), 0, name .. ": no literal node-version")
    local setups = #each(workflow, "uses: actions/setup%-node@")
    local fromFile = #each(workflow, "node%-version%-file: driver/%.node%-version")
    T.eq(fromFile, setups, ("%s: its %d setup-node step(s) read driver/.node-version"):format(name, setups))
end

-- ─── Lua ───

T.section("Lua: luaVersion of the workflows")

local luaImage = composeImage(compose, "lua") or ""
local luaVersion = luaImage:match("^nickblah/lua:(%d+%.%d+%.%d+)@")
T.check(luaVersion ~= nil and luaVersion:match("^5%.4%.") ~= nil, "the local Lua image is an exact 5.4.x: " .. luaImage)
T.check(luaImage:match(DIGEST) ~= nil, "the local Lua image is pinned by digest")

--- The value of a `luaVersion:` line, whatever its quoting ('5.4.9', "5.4.9" or 5.4.9).
local function yamlScalar(raw)
    local value = raw:gsub("%s+#.*$", ""):gsub("%s+$", "")
    return value:match("^'([^']*)'$") or value:match('^"([^"]*)"$') or value
end

local luaSetups = 0
for _, name in ipairs(WORKFLOWS) do
    local workflow = readFile(".github/workflows/" .. name)
    local setups = #each(workflow, "uses: leafo/gh%-actions%-lua@")
    local versions = each(workflow, "luaVersion:[ \t]*([^\n]*)")
    T.eq(#versions, setups, ("%s: each of its %d setup-lua step(s) sets luaVersion"):format(name, setups))
    for _, raw in ipairs(versions) do
        T.eq(yamlScalar(raw), luaVersion, name .. ": luaVersion is the Lua of the local image")
    end
    luaSetups = luaSetups + setups
end
T.check(luaSetups >= 2, "test.yml and driver.yml set up Lua")

local luacheckImage = readFile("scripts/luacheck/Dockerfile"):match("\nFROM (%S+)") or ""
T.eq(luacheckImage:match("^nickblah/lua:(%d+%.%d+%.%d+)%-luarocks@"), luaVersion,
    "the luacheck image (scripts/luacheck/Dockerfile) is that Lua: " .. luacheckImage)
T.check(luacheckImage:match(DIGEST) ~= nil, "the luacheck image is pinned by digest")

-- ─── Dependabot ───

T.section("Dependabot watches the pins")

local dependabot = readFile(".github/dependabot.yml")
T.check(dependabot:find("package-ecosystem: docker-compose\n    directory: /driver/tests/docker", 1, true) ~= nil,
    "docker-compose ecosystem on driver/tests/docker (database and toolchain images)")

-- ─── Pinned images run with the least access ───

T.section("pinned images: no root, read-only sources")

local luaTests = readFile("scripts/lua-tests.sh")
T.check(luaTests:find('--user "$(id -u):$(id -g)"', 1, true) ~= nil, "lua-tests.sh runs the Lua image as the caller")
T.check(luaTests:find('-v "$ROOT":/app:ro', 1, true) ~= nil, "lua-tests.sh mounts the repository read-only")
local hostnameTls = readFile("driver/tests/docker/hostname-tls.sh")
T.check(hostnameTls:find('-v "$DRIVER:$DRIVER:ro"', 1, true) ~= nil, "hostname-tls.sh mounts the driver read-only")

T.section("nightly fuzz: the seed is checked before it is printed")

local nightly = readFile(".github/workflows/driver-nightly.yml")
local seedCheck = nightly:find("''|*[!0-9]*)", 1, true)
local summary = nightly:find("GITHUB_STEP_SUMMARY", 1, true)
T.check(seedCheck ~= nil and summary ~= nil and seedCheck < summary,
    "a seed that is not a plain integer fails before reaching the step summary")
T.check(nightly:find("entier de 0 a 4294967295", 1, true) ~= nil, "the seed input states the range seed.ts accepts")

-- ─── Bun only ───

T.section("Bun is the only JavaScript package manager")

local function findFiles(expression)
    local pipe = assert(io.popen(("find . \\( -path ./.git -o -path '*/node_modules' \\) -prune -o %s -print 2>/dev/null")
        :format(expression)))
    local paths = {}
    for line in pipe:lines() do paths[#paths + 1] = line:gsub("^%./", "") end
    pipe:close()
    return paths
end

local foreignLocks = findFiles("\\( -name package-lock.json -o -name pnpm-lock.yaml -o -name yarn.lock \\)")
T.eq(#foreignLocks, 0, "no npm, pnpm or yarn lockfile: " .. table.concat(foreignLocks, ", "))
T.check(io.open("driver/bun.lock") ~= nil and io.open("docs/bun.lock") ~= nil, "driver/ and docs/ keep a bun.lock")

local FOREIGN_TOOLS = { "npm", "npx", "pnpm", "yarn" }
local commandFiles = { "driver/package.json", "docs/package.json" }
for _, name in ipairs(WORKFLOWS) do commandFiles[#commandFiles + 1] = ".github/workflows/" .. name end
for _, path in ipairs(findFiles("-path './scripts/*' -name '*.sh'")) do commandFiles[#commandFiles + 1] = path end
for _, path in ipairs(commandFiles) do
    local text = readFile(path)
    for _, tool in ipairs(FOREIGN_TOOLS) do
        T.check(not text:find("%f[%w]" .. tool .. "%s"), ("%s runs no %s"):format(path, tool))
    end
end

-- ─── Pinned actions ───

T.section("GitHub Actions are pinned by full SHA with the version in a comment")

for _, name in ipairs(WORKFLOWS) do
    for ref in readFile(".github/workflows/" .. name):gmatch("uses:%s*([^\n]+)") do
        if not ref:match("^%./") then
            T.check(ref:match("^[%w%-_%.]+/[%w%-_%./]+@" .. ("%x"):rep(40) .. " # v%d") ~= nil,
                name .. ": " .. ref .. " is pinned by SHA with a # vX comment")
        end
    end
end

-- ─── Driver dependencies ───

T.section("the driver ships no runtime dependency")

T.check(next(driverPackage.dependencies or {}) == nil,
    "driver/package.json has no dependencies: mysql2 and pg stay devDependencies (test oracles)")

T.finish()
