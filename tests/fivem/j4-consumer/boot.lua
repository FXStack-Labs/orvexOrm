-- tests/fivem/j4-consumer/boot.lua
-- J4 criterion: a database started after orvexorm. With `set orvex_j4_boot_migrate 1`, this
-- resource calls ORM.ready() at start, then applies (and rolls back) a migration through the
-- bundled driver; `orvexj4 boot` runs the same by hand. Printing is the purpose of this resource.
-- luacheck: globals OrvexJ4Boot

local SELF = GetCurrentResourceName()
local ORM = OrvexORM

local function nowMs() return GetGameTimer() end

local function say(text) print(("[%s] %s"):format(SELF, text)) end

local function runBoot()
    local startedAt = nowMs()
    ORM.setAdapter(OrvexAdapter.new(OrvexDriver.new()))
    local ok, err = pcall(function()
        ORM.ready()
        ORM.migrations({
            {
                name = "j4_boot_001_create_boot_items",
                up = function(schema)
                    schema:create("j4_boot_items", function(t)
                        t:id()
                        t:string("label", 40)
                    end)
                end,
                down = function(schema) schema:drop("j4_boot_items") end,
            },
        })
        local count = ORM.migrate()
        say(("boot : base prête après %d ms, %d migration(s) appliquée(s)"):format(nowMs() - startedAt, count))
        ORM.rollback()
    end)
    if not ok then say(("boot : ÉCHEC après %d ms : %s"):format(nowMs() - startedAt, tostring(err))) end
end

OrvexJ4Boot = runBoot

if GetConvarInt("orvex_j4_boot_migrate", 0) == 1 then CreateThread(runBoot) end
