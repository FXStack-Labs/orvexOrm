-- tests/test_release.lua
-- Release readiness (plan 2.0 J14): the version line, the CHANGELOG section that
-- release.yml looks for, the docs label rule, the committed driver bundle, and the
-- package layout of release.yml (no driver/ sources needed at runtime).
-- Run: sh scripts/lua-tests.sh tests/test_release.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local T = require("tests.support.harness")

local RUN_FROM_ROOT = "run the suite from the repository root"
local VERSION_LINE = 6
local DEV_SUFFIX = "%-dev$"

local function readFile(path)
    local file = io.open(path, "rb")
    if not file then error(("cannot read %s: %s"):format(path, RUN_FROM_ROOT), 0) end
    local text = file:read("a")
    file:close()
    return text
end

local function fileExists(path)
    local file = io.open(path, "rb")
    if not file then return false end
    file:close()
    return true
end

local function lineAt(text, wanted)
    local index = 0
    for line in (text .. "\n"):gmatch("([^\n]*)\n") do
        index = index + 1
        if index == wanted then return line end
    end
    return nil
end

--- Same rule as release.yml: MAJOR.MINOR.PATCH with an optional -PRERELEASE.
local function isReleaseVersion(version)
    local core, pre = version:match("^(%d+%.%d+%.%d+)(.*)$")
    if not core then return false end
    return pre == "" or pre:match("^%-[%w%.]+$") ~= nil
end

--- `## [...]` headings of the CHANGELOG, in order.
local function changelogSections(changelog)
    local sections = {}
    for heading in changelog:gmatch("\n## %[([^%]]+)%]") do sections[#sections + 1] = heading end
    return sections
end

--- Text of one `## [name]` section, up to the next `## [`.
local function sectionBody(changelog, name)
    local start = changelog:find("\n## [" .. name .. "]", 1, true)
    if not start then return nil end
    local nextStart = changelog:find("\n## %[", start + 1)
    return changelog:sub(start, (nextStart or #changelog + 1) - 1)
end

local manifest = readFile("fxmanifest.lua")
local changelog = readFile("CHANGELOG.md")
local version = manifest:match("\nversion '([^']+)'")

T.section("version line")

T.eq(lineAt(manifest, VERSION_LINE), ("version '%s'"):format(tostring(version)),
    "fxmanifest.lua:6 is the version line (single source of the version)")
T.check(version ~= nil and isReleaseVersion(version), "the version passes the tag rule of release.yml")
T.check(not manifest:find("\nversion '", (manifest:find("\nversion '", 1, true) or 0) + 1, true),
    "fxmanifest.lua declares one version only")

T.section("CHANGELOG")

local sections = changelogSections(changelog)
T.eq(sections[1], "Non publié", "the first section is [Non publié] (CONTRIBUTING.md)")
if version and not version:match(DEV_SUFFIX) then
    local body = sectionBody(changelog, version)
    T.check(body ~= nil, ("CHANGELOG.md has the '## [%s]' section release.yml requires"):format(version))
    T.match(body, "^\n## %[[^%]]+%] %- %d%d%d%d%-%d%d%-%d%d\n", "the version section is dated")
    T.eq(sections[2], version, "the version section comes right after [Non publié]")
end

--- Between releases, [Non publié] collects new entries (CONTRIBUTING.md), so it may
--- only be required empty on the tagged release commit itself: release.yml calls
--- test.yml, which sets ORVEX_RELEASE_TAG to the tag name on a tag run only.
local releaseTag = os.getenv("ORVEX_RELEASE_TAG") or ""
if releaseTag ~= "" then
    T.eq(releaseTag, "v" .. tostring(version), "the release tag matches the manifest version")
    local unreleased = sectionBody(changelog, "Non publié") or ""
    local entries = unreleased:gsub("^\n## %[[^%]]+%][^\n]*", ""):gsub("%s", "")
    T.eq(entries, "", "[Non publié] has no content on a release tag (entries moved to the version section)")
end
local testWorkflow = readFile(".github/workflows/test.yml")
T.check(testWorkflow:find("ORVEX_RELEASE_TAG: ${{ github.ref_type == 'tag' && github.ref_name || '' }}", 1, true)
    ~= nil, "test.yml passes the tag name to this suite on a tag run only")

T.section("docs label")

--- docs/scripts/orvex-version.ts: a stable manifest labels the docs with itself; a
--- pre-release manifest labels them with the first line of the whole CHANGELOG that
--- matches RELEASED_SECTION (mirrored here), never with a pre-release section.
local RELEASED_SECTION_TS = [[const RELEASED_SECTION = /^## \[(\d+\.\d+\.\d+)\]/m;]]
local versionScript = readFile("docs/scripts/orvex-version.ts")
T.check(versionScript:find(RELEASED_SECTION_TS, 1, true) ~= nil,
    "orvex-version.ts still uses the RELEASED_SECTION rule mirrored by this suite")
local latestReleased = ("\n" .. changelog):match("\n## %[(%d+%.%d+%.%d+)%]")
T.check(latestReleased ~= nil, "the CHANGELOG has a stable release section for the docs label")
local docsLabel = version
if version and version:find("-", 1, true) then docsLabel = latestReleased end
T.eq(docsLabel, latestReleased, "the docs label is the latest stable CHANGELOG section")
T.match(sectionBody(changelog, tostring(docsLabel)) or "", "^\n## %[[^%]]+%] %- %d%d%d%d%-%d%d%-%d%d\n",
    "the docs label names a dated, released section")

T.section("driver bundle")

local bundle = readFile("dist/orvex-driver.js")
T.eq(bundle:match("^// OrvexORM driver ([^%s]+)%. "), version,
    "dist/orvex-driver.js was rebuilt for the manifest version")
T.check(bundle:find(('var ORVEX_VERSION = "%s";'):format(tostring(version)), 1, true) ~= nil,
    "the Node guard of the bundle reports the manifest version")
T.check(not bundle:find('require("mysql2")', 1, true) and not bundle:find('require("pg")', 1, true),
    "the bundle does not load mysql2 or pg")

T.section("release package")

--- Top-level entries release.yml copies into the zip.
local PACKAGED_DIRS = { "core/", "database/", "utils/", "lib/" }
local PACKAGED_FILES = {
    ["dist/orvex-driver.js"] = true, ["fxmanifest.lua"] = true, ["studio.html"] = true,
    ["README.md"] = true, ["LICENSE"] = true,
}

local function isPackaged(path)
    if PACKAGED_FILES[path] then return true end
    for _, dir in ipairs(PACKAGED_DIRS) do
        if path:sub(1, #dir) == dir then return true end
    end
    return false
end

local referenced = {}
for path in manifest:gmatch("'([^']+%.[%a]+)'") do
    if path:match("%.lua$") or path:match("%.html$") or path:match("%.json$")
        or path:match("%.sql$") or path:match("%.js$") then
        referenced[#referenced + 1] = path
    end
end

T.check(#referenced > 1, "fxmanifest.lua references the shipped scripts")
local outside, missing, fromDriver = {}, {}, {}
for _, path in ipairs(referenced) do
    if not isPackaged(path) then outside[#outside + 1] = path end
    if not fileExists(path) then missing[#missing + 1] = path end
    if path:sub(1, 7) == "driver/" then fromDriver[#fromDriver + 1] = path end
end
T.eq(table.concat(outside, ", "), "", "every manifest path is inside the release package")
T.eq(table.concat(missing, ", "), "", "every manifest path exists in the repository")
T.eq(table.concat(fromDriver, ", "), "", "no manifest path points into driver/ (sources are not shipped)")
for path in pairs(PACKAGED_FILES) do
    T.check(fileExists(path), ("%s exists for the package"):format(path))
end

local release = readFile(".github/workflows/release.yml")
T.check(release:find("cp dist/orvex-driver.js", 1, true) ~= nil, "release.yml ships dist/orvex-driver.js")
local copiedDirs = release:match('\n%s*cp %-r ([^\n]-) "%$PACKAGE_DIR/"\n')
T.eq(copiedDirs, table.concat(PACKAGED_DIRS, " "), "release.yml copies exactly core/, database/, utils/ and lib/")
T.check(copiedDirs ~= nil and not copiedDirs:find("driver", 1, true), "release.yml does not ship driver/")

T.section("dependabot auto-merge (S19)")
local autoMerge = readFile(".github/workflows/dependabot-auto-merge.yml")
local mergeJob = autoMerge:match("\n  merge:\n(.-)\n  %S") or ""
local mergeCondition = mergeJob:match("\n    if: ([^\n]+)") or ""
T.check(autoMerge:find("package-ecosystem: ${{ steps.metadata.outputs.package-ecosystem }}", 1, true) ~= nil,
    "the metadata job exposes the package ecosystem")
T.check(mergeCondition:find("needs.metadata.outputs.package-ecosystem != 'github_actions'", 1, true) ~= nil,
    "GitHub Actions bumps are never merged without a human review")
-- fetch-metadata reads the ecosystem from the branch name: dependabot/docker_compose/...
T.check(mergeCondition:find("needs.metadata.outputs.package-ecosystem != 'docker_compose'", 1, true) ~= nil,
    "test image bumps (docker-compose) are never merged without a human review")
local alertJob = autoMerge:match("\n  alert:\n(.-)$") or ""
local alertCondition = alertJob:match("\n    if: ([^\n]+)") or ""
T.check(alertCondition:find("needs.metadata.outputs.package-ecosystem == 'docker_compose'", 1, true) ~= nil,
    "a docker-compose bump is flagged for review")
local _, reviewMentions = alertJob:gsub("package%-ecosystem == 'docker_compose'", "")
T.check(reviewMentions >= 2, "the alert message names a docker-compose bump as one to review by hand")

T.finish()
