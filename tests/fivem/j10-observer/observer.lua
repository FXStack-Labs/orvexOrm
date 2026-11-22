-- tests/fivem/j10-observer/observer.lua
-- J10 check: `orvexj10watch` polls the row id 1 of orvex_j10_accounts with FOR UPDATE NOWAIT
-- in its own interactive transaction. When orvex-j10-consumer stops while it holds the lock,
-- this prints how long after the stop the lock became free (criterion: under 1 s), then the
-- driver's session count. Printing is the purpose.

local SELF = GetCurrentResourceName()
local CONSOLE_SOURCE = 0
local WATCHED = "orvex-j10-consumer"
local POLL_MS = 50
local WATCH_LIMIT_MS = 30000
local ORM = OrvexORM

local stoppedAt

AddEventHandler("onResourceStop", function(name)
    if name == WATCHED then stoppedAt = GetGameTimer() end
end)

local function lockFree()
    local ok = ORM.interactive(function(tx)
        tx:query("SELECT id FROM orvex_j10_accounts WHERE id = ? FOR UPDATE NOWAIT", { 1 })
    end, { timeoutMs = 5000 })
    return ok
end

RegisterCommand("orvexj10watch", function(source)
    if source ~= CONSOLE_SOURCE then return end
    CreateThread(function()
        stoppedAt = nil
        print(("[%s] verrou libre au départ : %s"):format(SELF, tostring(lockFree())))
        local startedAt = GetGameTimer()
        while GetGameTimer() - startedAt < WATCH_LIMIT_MS do
            if stoppedAt and lockFree() then
                local elapsed = GetGameTimer() - stoppedAt
                local open = exports.orvexorm:stats().value.sessions.open
                print(("[%s] verrou libéré %d ms après l'arrêt de %s : %s (sessions ouvertes : %d)")
                    :format(SELF, elapsed, WATCHED, elapsed < 1000 and "OK" or "ÉCHEC", open))
                return
            end
            Wait(POLL_MS)
        end
        print(("[%s] ÉCHEC : verrou toujours pris"):format(SELF))
    end)
end, true)

print(("[%s] prêt : `orvexj10 hold`, `orvexj10watch`, puis `stop %s`"):format(SELF, WATCHED))
