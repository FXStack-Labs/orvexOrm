-- tests/fivem/j13-spoof/spoof.lua
-- J13 review check: run `orvexj13spoof`, then `orvexj13 shutdown spoofed`. It raises
-- txAdmin:events:serverShuttingDown with TriggerEvent from this resource, not from txAdmin's
-- `monitor`: the ORM.onShutdown callback of orvex-j13-consumer must not run. Printing is the
-- purpose.

local CONSOLE_SOURCE = 0

RegisterCommand("orvexj13spoof", function(source)
    if source ~= CONSOLE_SOURCE then return end
    TriggerEvent("txAdmin:events:serverShuttingDown", { delay = 5000, author = "recette", message = "test" })
    print("[orvex-j13-spoof] faux arrêt txAdmin envoyé : tapez `orvexj13 shutdown spoofed`")
end, true)

print("[orvex-j13-spoof] prêt : `orvexj13spoof`, puis `orvexj13 shutdown spoofed`")
