-- tests/test_sql_lexer_cache.lua
-- utils/sql_lexer.lua: the bounded per-dialect cache for quoteColumnList
-- (Lexer.newColumnListCache / Lexer.quoteColumnListCached). It must return
-- exactly what the uncached quoteColumnList returns (warm and cold), stay
-- bounded in size, and never mix two dialects' quoting — each dialect owns its
-- own cache. quoteColumnList is pure in (columns, rules, quoteId), and a
-- dialect's rules and quoteId are fixed, so the column-list string is a
-- complete key.
-- Run: sh scripts/lua-tests.sh tests/test_sql_lexer_cache.lua

package.path = "./?/init.lua;./?.lua;" .. package.path

local T = require("tests.support.harness")
local Lexer = require("utils.sql_lexer")

local MY = Lexer.RULES.mysql
local PG = Lexer.RULES.postgres

local function backtick(name) return "`" .. (name:gsub("`", "``")) .. "`" end
local function dquote(name) return '"' .. (name:gsub('"', '""')) .. '"' end

-- A column-list string stresses each branch of quoteColumnList: plain column,
-- qualified column, star, expression, alias and a bare keyword (passed verbatim).
local SAMPLES = {
    "*",
    "id",
    "identifier, name, job, money",
    "t.id, t.name",
    "COUNT(*) AS n",
    "created_at AS created",
    "CURRENT_TIMESTAMP",
}

-- ─── Correctness: cached == uncached, cold then warm ───────────────
T.section("quoteColumnListCached matches quoteColumnList")
local cache = Lexer.newColumnListCache()
for _, cols in ipairs(SAMPLES) do
    local want = Lexer.quoteColumnList(cols, MY, backtick)
    T.eq(Lexer.quoteColumnListCached(cache, cols, MY, backtick), want, "cold: " .. cols)
    T.eq(Lexer.quoteColumnListCached(cache, cols, MY, backtick), want, "warm: " .. cols)
end

-- ─── Each dialect keeps its own cache: no cross-contamination ──────
T.section("separate caches never mix quoting")
local myCache = Lexer.newColumnListCache()
local pgCache = Lexer.newColumnListCache()
T.eq(Lexer.quoteColumnListCached(myCache, "id, name", MY, backtick), "`id`, `name`",
    "mysql cache quotes with backticks")
T.eq(Lexer.quoteColumnListCached(pgCache, "id, name", PG, dquote), '"id", "name"',
    "postgres cache quotes with double quotes")
T.eq(Lexer.quoteColumnListCached(myCache, "id, name", MY, backtick), "`id`, `name`",
    "mysql cache is unchanged after a postgres cache is used")

-- ─── Bounded: many distinct lists stay correct and never grow unbounded ──
T.section("cache stays bounded and correct past its limit")
local big = Lexer.newColumnListCache()
for i = 1, Lexer.COLUMN_LIST_CACHE_MAX * 3 do
    local cols = ("c%d, name"):format(i)
    T.eq(Lexer.quoteColumnListCached(big, cols, MY, backtick),
        Lexer.quoteColumnList(cols, MY, backtick), "bounded entry " .. i)
end
T.check(big.n <= Lexer.COLUMN_LIST_CACHE_MAX, "cache size never exceeds COLUMN_LIST_CACHE_MAX")

T.finish()
