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

--- docs/scripts/orvex-version.ts (ARGUS A-06): a stable manifest labels the current
--- docs with itself; a pre-release labels them "MAJOR.MINOR (préversion)" and the
--- latest stable CHANGELOG section (RELEASED_SECTION, mirrored here) stays published
--- as a frozen docs version listed in docs/versions.json.
local RELEASED_SECTION_TS = [[const RELEASED_SECTION = /^## \[(\d+\.\d+\.\d+)\]/m;]]
local versionScript = readFile("docs/scripts/orvex-version.ts")
T.check(versionScript:find(RELEASED_SECTION_TS, 1, true) ~= nil,
    "orvex-version.ts still uses the RELEASED_SECTION rule mirrored by this suite")
T.check(versionScript:find('fr: "préversion"', 1, true) ~= nil and versionScript:find('en: "pre-release"', 1, true) ~= nil,
    "orvex-version.ts labels a pre-release préversion / pre-release")
local latestReleased = ("\n" .. changelog):match("\n## %[(%d+%.%d+%.%d+)%]")
T.check(latestReleased ~= nil, "the CHANGELOG has a stable release section")
T.match(sectionBody(changelog, tostring(latestReleased)) or "", "^\n## %[[^%]]+%] %- %d%d%d%d%-%d%d%-%d%d\n",
    "the latest stable section is dated")
if version and version:find("-", 1, true) then
    local versions = readFile("docs/versions.json")
    T.check(versions:find('"' .. tostring(latestReleased) .. '"', 1, true) ~= nil,
        "docs/versions.json keeps the stable docs published during a pre-release")
    T.check(fileExists(("docs/versioned_docs/version-%s/installation.md"):format(tostring(latestReleased))),
        "the stable docs snapshot exists (English)")
    T.check(fileExists(("docs/i18n/fr/docusaurus-plugin-content-docs/version-%s/installation.md")
        :format(tostring(latestReleased))), "the stable docs snapshot exists (French)")
end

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
    ["README.md"] = true, ["README.fr.md"] = true, ["LICENSE"] = true,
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

--- The root files of the zip: the plain `cp <files> "$PACKAGE_DIR/"` line (without -r) must
--- name every packaged file but the bundle, which has its own line checked above.
local copiedFiles = {}
for args in release:gmatch('\n%s*cp ([^\n]-) "%$PACKAGE_DIR/"\n') do
    if args:sub(1, 3) ~= "-r " then
        for name in args:gmatch("%S+") do copiedFiles[name] = true end
    end
end
local notCopied = {}
for path in pairs(PACKAGED_FILES) do
    if path ~= "dist/orvex-driver.js" and not copiedFiles[path] then notCopied[#notCopied + 1] = path end
end
table.sort(notCopied)
T.eq(table.concat(notCopied, ", "), "", "release.yml copies every packaged root file (fxmanifest.lua, studio.html, READMEs, LICENSE)")

T.section("release notes (A-24)")

--- release.yml writes the GitHub release page with scripts/release-notes.sh: the
--- CHANGELOG section of the tag plus the install steps, never `git log`.
local function run(command)
    local pipe = assert(io.popen(command .. " 2>/dev/null; echo \"exit=$?\""))
    local output = pipe:read("a")
    pipe:close()
    local status = output:match("exit=(%d+)%s*$")
    return output:gsub("exit=%d+%s*$", ""), tonumber(status)
end

T.check(release:find("scripts/release-notes.sh", 1, true) ~= nil, "release.yml builds its notes with scripts/release-notes.sh")
T.check(not release:find("git log", 1, true), "release.yml no longer lists commit subjects as release notes")
local notes, notesStatus = run(("sh scripts/release-notes.sh '%s'"):format(tostring(version)))
T.eq(notesStatus, 0, "release-notes.sh succeeds for the manifest version")
T.match(notes, "^## OrvexORM v" .. tostring(version):gsub("%p", "%%%0") .. "\n", "the notes start with the version title")
T.check(notes:find("set orvex_connection_string", 1, true) ~= nil, "the notes tell to set orvex_connection_string")
local installBlock = notes:match("^(.-)\n## Changements\n") or ""
T.check(installBlock:find("jamais `setr` ni `sets`", 1, true) ~= nil,
    "the install steps, before ## Changements, warn: jamais `setr` ni `sets`")
T.check(notes:find("12913", 1, true) ~= nil, "the notes name the FXServer 12913 requirement")
T.check(notes:find("ensure orvexorm", 1, true) ~= nil, "the notes end the install with ensure orvexorm")
local body = (sectionBody(changelog, tostring(version)) or ""):gsub("^\n## [^\n]*\n", "")
local firstEntry = body:match("[^\n]*%S[^\n]*") or "<none>"
T.check(notes:find(firstEntry, 1, true) ~= nil, "the notes carry the CHANGELOG section of the version")
T.check(not notes:find("\n## %[") , "the notes stop before the next CHANGELOG section")
local _, unknownStatus = run("sh scripts/release-notes.sh 0.0.0-none")
T.check(unknownStatus ~= 0, "release-notes.sh fails for a version without CHANGELOG section")
--- awk -v expands backslash escapes: "\\062" is the octal escape of "2", so without its own check
--- the script would publish the notes of 2.x under a forged title. It rejects any version
--- outside the release.yml rule with status 2, before reading the CHANGELOG.
for _, bad in ipairs({ "\\062" .. tostring(version):sub(2), "2.0.0-<b>", "2.0", "2.0.0\\n## [1.3.0]" }) do
    local _, badStatus = run(("sh scripts/release-notes.sh '%s'"):format(bad))
    T.eq(badStatus, 2, ("release-notes.sh rejects the version %s (status 2)"):format(bad))
end

T.section("LuaLS globals (A-24)")

local luacheckrc = readFile(".luacheckrc")
local luarc = readFile(".luarc.json")
local fivemList = luacheckrc:match("local fivemGlobals = (%b{})") or ""
local MIN_FIVEM_GLOBALS = 10
local missingInLuarc, fivemNames = {}, 0
for name in fivemList:gmatch('"([%w_]+)"') do
    fivemNames = fivemNames + 1
    if not luarc:find('"' .. name .. '"', 1, true) then missingInLuarc[#missingInLuarc + 1] = name end
end
T.check(fivemNames >= MIN_FIVEM_GLOBALS,
    ("the check compares the FiveM globals of .luacheckrc (%d names read, %d expected at least)")
        :format(fivemNames, MIN_FIVEM_GLOBALS))
T.eq(table.concat(missingInLuarc, ", "), "", "every FiveM global of .luacheckrc is declared in .luarc.json")

T.section("luacheck toolchain (G5)")

--- CI and the local image (scripts/luacheck/Dockerfile) install the same three rocks from
--- files checked against one hash list, never from an unverified registry lookup.
local ROCKS_SUMS = "scripts/luacheck/rocks.sha256"
local rockSums = fileExists(ROCKS_SUMS) and readFile(ROCKS_SUMS) or ""
local _, pinnedRocks = rockSums:gsub("%x+  [%w%.%-]+%.src%.rock\n", "")
T.eq(pinnedRocks, 3, ROCKS_SUMS .. " pins argparse, luafilesystem and luacheck")
local dockerfile = readFile("scripts/luacheck/Dockerfile")
T.check(testWorkflow:find('SUMS="$GITHUB_WORKSPACE/' .. ROCKS_SUMS .. '"', 1, true) ~= nil
    and testWorkflow:find('sha256sum -c "$SUMS"', 1, true) ~= nil, "test.yml checks the rocks against " .. ROCKS_SUMS)
T.check(not testWorkflow:find("<<'SUMS'", 1, true), "test.yml keeps no second copy of the rock hashes")
T.check(dockerfile:find("sha256sum -c rocks.sha256", 1, true) ~= nil, "the luacheck image checks the rocks against the same list")
T.check(not dockerfile:find("luarocks install luacheck", 1, true) and dockerfile:find("--deps-mode=none", 1, true) ~= nil,
    "the luacheck image installs the verified files only (--deps-mode=none)")
local luacheckScript = readFile("scripts/luacheck.sh")
T.check(luacheckScript:find("sha256sum", 1, true) ~= nil, "scripts/luacheck.sh tags the image with a hash of its build files")

T.section("handover (A-23, A-29)")

local gitignore = readFile(".gitignore")
T.check(("\n" .. gitignore .. "\n"):find("\naaa%-reports/\n") ~= nil, "aaa-reports/ (local audit reports) is ignored by git")
local checklist = readFile("tests/fivem/CHECKLIST.md")
local listing = run("ls tests/fivem")
local missingResources = {}
for name in listing:gmatch("[^\n]+") do
    local named = checklist:find("`" .. name .. "`", 1, true) or checklist:find("`" .. name .. "/`", 1, true)
    if name:match("^j%d+%-") and not named then
        missingResources[#missingResources + 1] = name
    end
end
T.check(listing:find("j0-consumer", 1, true) ~= nil, "tests/fivem lists the test resources")
T.eq(table.concat(missingResources, ", "), "", "CHECKLIST.md names every tests/fivem/j* resource")
T.check(checklist:find("](RESULTS-", 1, true) ~= nil, "CHECKLIST.md links to the RC results")
T.match(checklist, "^# [^\n]*RC", "CHECKLIST.md is titled for the RC recipe")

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
