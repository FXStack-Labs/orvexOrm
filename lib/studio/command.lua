-- lib/studio/command.lua
-- The `orvexstudio` console command: starts a Studio session and prints its
-- URL, or stops it with `orvexstudio stop`.

local Logger  = OrvexLogger or require("utils.logger")
local Token   = OrvexStudioToken or require("lib.studio.token")
local Network = OrvexStudioNetwork or require("lib.studio.network")
local Session = OrvexStudioSession or require("lib.studio.session")

--- Bytes pulled from the driver at activation: one block covers a whole Studio session's
--- page loads (one nonce per load), so no refill is needed.
local NONCE_POOL_BYTES = 2048
local NONCE_WEAK_WARNING = "No /dev/urandom on this host and the driver could not provide secure "
    .. "randomness: the CSP nonce is weaker on this host (math.random). The page has no HTML injection "
    .. "sink for database values, so the nonce is defense-in-depth only. The token itself stays secure."

-- On hosts without /dev/urandom (Windows), fill the Studio nonce pool from the bundled
-- driver's node:crypto (strong on every platform). Best-effort and off the activation
-- path (a background thread): a custom driver without randomBytes, or an unreachable one,
-- leaves the math.random last resort and prints the warning once.
local function primeNoncePool()
    if not Token.needsEntropyPool() then return end
    Citizen.CreateThread(function()
        local ok, driver = pcall(function() return OrvexORM.getAdapter().driver end)
        if ok and driver and driver.randomBytes then
            local filled, hex = pcall(driver.randomBytes, driver, NONCE_POOL_BYTES)
            if filled and type(hex) == "string" and #hex > 0 then
                Token.fillNoncePool(hex)
                print("^2[OrvexORM Studio]^0 CSP nonce: using the driver's secure RNG (node:crypto).")
                return
            end
        end
        print("^3[OrvexORM Studio] " .. NONCE_WEAK_WARNING .. "^0")
    end)
end

local function stop()
    if not Session.isActive() then
        print("^1[OrvexORM Studio] Not running.^0")
        return
    end
    Session.reset()
    print("^2[OrvexORM Studio]^0 Studio stopped.")
end

--- FXServer's HTTP port: netPort, set by the first endpoint_add_tcp (30120 in the default server.cfg).
---@return integer
local function httpPort()
    local port = math.tointeger(tonumber(GetConvar("netPort", "")))
    if port and port >= 1 and port <= 65535 then return port end
    return 30120
end

---@param token string
---@param allowListLabel string
local function printBanner(token, allowListLabel)
    -- Get the resource HTTP endpoint
    local endpoint = GetCurrentResourceName()
    local port = httpPort()

    print("")
    print("^5══════════════════════════════════════════════════^0")
    print("^5  OrvexORM Studio^0")
    print("^5══════════════════════════════════════════════════^0")
    print("")
    print("^2  URL : ^6http://localhost:" .. port .. "/" .. endpoint .. "/?token=" .. token .. "^0")
    print("^1  This URL holds the token: console output may be mirrored to txAdmin and log files, stop the Studio when done.^0")
    print("")
    print("^2  Allowed addresses : ^6" .. (allowListLabel ~= "" and allowListLabel or "none") .. "^0 (convar orvex_studio_allow)")
    print("")
    print("^3  Open it as localhost or by IP address: other host names need the convar orvex_studio_host.^0")
    print("^3  The allowlist and the lockout use the TCP peer address (req.address).^0")
    print("^3  Behind a reverse proxy on the same host every client looks like 127.0.0.1:^0")
    print("^3  the loopback default then admits everyone the proxy serves.^0")
    print("")
    print("^3  Share this URL only with trusted people.^0")
    print("^3  Traffic is plain HTTP: from a remote machine, use an SSH tunnel^0")
    print(("^3  (ssh -L %d:127.0.0.1:%d user@server) instead of widening the allowlist.^0"):format(port, port))
    print("^3  Stop the Studio as soon as you are done.^0")
    print("^3  Type 'orvexstudio stop' to stop.^0")
    print("^3  This Studio session expires after 30 minutes.^0")
    print("")
    print("^5══════════════════════════════════════════════════^0")
    print("")
end

local function start()
    if Session.isLive() then
        print("^3[OrvexORM Studio] Already running. Use 'orvexstudio stop' to stop.^0")
        return
    end
    Session.reset()

    local token, tokenError = Token.generate()
    if not token then
        Logger.error("Studio activation refused", { technicalMessage = tokenError })
        print("^1[OrvexORM Studio] " .. tokenError .. "^0")
        return
    end
    Token.prepareNonceSource(token)
    local allowListLabel = Network.configure()
    Session.start(token)
    printBanner(token, allowListLabel)
    primeNoncePool()
end

---@param source integer 0 for the server console
---@param args string[]
local function run(source, args)
    if source ~= 0 then
        print("^1[OrvexORM Studio] Console only.^0")
        return
    end
    if args[1] == "stop" then return stop() end
    start()
end

---@class OrvexStudioCommandModule
local Command = {
    run = run,
}

OrvexStudioCommand = Command
return Command
