-- tests/fivem/j10-spoof/spoof.lua
-- J10 review check: run `orvexj10 hold` (or `holdsleep`) first, then `orvexj10spoof`. It raises
-- onResourceStop for orvex-j10-consumer and for orvexorm with TriggerEvent: the driver must keep
-- the consumer's session and keep answering, and the consumer's pending call must not be
-- released. Printing is the purpose.

local CONSOLE_SOURCE = 0
local VICTIM = "orvex-j10-consumer"
local SETTLE_MS = 300

RegisterCommand("orvexj10spoof", function(source)
    if source ~= CONSOLE_SOURCE then return end
    CreateThread(function()
        local before = exports.orvexorm:stats().value.sessions.open
        TriggerEvent("onResourceStop", VICTIM)
        TriggerEvent("onResourceStop", "orvexorm")
        Wait(SETTLE_MS)
        local after = exports.orvexorm:stats().value.sessions.open
        local ping = exports.orvexorm:ping()
        local passed = before > 0 and before == after and ping.ok
        print(("[orvex-j10-spoof] sessions avant %d, après %d, ping %s : %s")
            :format(before, after, tostring(ping.ok), passed and "OK" or "ÉCHEC"))
    end)
end, true)

print("[orvex-j10-spoof] prêt : `orvexj10 hold`, puis `orvexj10spoof`")
