-- lib/studio/network.lua
-- Who may reach the Studio: the client address allowlist and the Host /
-- Fetch Metadata checks that stop DNS rebinding and cross-site requests.

local StudioRequest = OrvexStudioRequest or require("lib.studio.request")

-- ─── Network allowlist ─────────────────────────────────────────────
-- Convar orvex_studio_allow: addresses or IPv4 CIDR ranges separated by
-- commas or spaces, "*" for any address. Loopback only by default.
-- Matched against req.address, the TCP peer: behind a same-host reverse
-- proxy every client is 127.0.0.1, so the default admits the whole proxy.

local DEFAULT_ALLOWED_ADDRESSES = "127.0.0.1, ::1"

---@type { any: boolean|nil, exact: string|nil, network: integer|nil, mask: integer|nil }[]
local allowedAddresses = {}

---@param address string|nil "ip:port", "[ipv6]:port", "::ffff:ipv4:port" or a bare IP
---@return string host lower-case host without port, IPv4-mapped prefix removed
local function hostFromAddress(address)
    if type(address) ~= "string" or address == "" then return "unknown" end
    local host = address:match("^%[(.-)%]")
        or address:match("^(.*%d+%.%d+%.%d+%.%d+):%d+$")
        or address
    return (host:lower():gsub("^::ffff:", ""))
end

---@return integer|nil
local function ipv4ToInteger(text)
    local a, b, c, d = text:match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
    if not a then return nil end
    local value = 0
    for _, octet in ipairs({ tonumber(a), tonumber(b), tonumber(c), tonumber(d) }) do
        if octet > 255 then return nil end
        value = value * 256 + octet
    end
    return value
end

local function parseAllowEntry(entry)
    if entry == "*" then return { any = true } end
    local base, bits = entry:match("^([%d%.]+)/(%d+)$")
    if base then
        local network, prefix = ipv4ToInteger(base), tonumber(bits)
        if not network or prefix > 32 then return nil end
        local mask = prefix == 0 and 0 or ((0xFFFFFFFF << (32 - prefix)) & 0xFFFFFFFF)
        return { network = network & mask, mask = mask }
    end
    if entry:match("^[%x%.:]+$") then return { exact = hostFromAddress(entry) } end
    return nil
end

local function loadAllowList()
    local spec = type(GetConvar) == "function" and GetConvar("orvex_studio_allow", DEFAULT_ALLOWED_ADDRESSES) or DEFAULT_ALLOWED_ADDRESSES
    if spec:match("^%s*$") then spec = DEFAULT_ALLOWED_ADDRESSES end
    local entries, labels = {}, {}
    for token in spec:gmatch("[^,%s]+") do
        local entry = parseAllowEntry(token)
        if entry then
            entries[#entries + 1] = entry
            labels[#labels + 1] = token
        else
            print(("^1[OrvexORM Studio] Ignoring invalid orvex_studio_allow entry: %s^0"):format(token))
        end
    end
    return entries, table.concat(labels, ", ")
end

local function allowEntryMatches(entry, host)
    if entry.any then return true end
    if entry.exact then return entry.exact == host end
    local value = ipv4ToInteger(host)
    return value ~= nil and (value & entry.mask) == entry.network
end

---@param host string
local function isAddressAllowed(host)
    for _, entry in ipairs(allowedAddresses) do
        if allowEntryMatches(entry, host) then return true end
    end
    return false
end

-- ─── Host and Fetch Metadata checks ────────────────────────────────
-- A DNS-rebound page reaches the Studio under its own host name, so the
-- Host header must be localhost, an IP literal (a rebinding attack needs a
-- name) or a name from the convar orvex_studio_host. A request a browser
-- marks cross-site is refused too. Both are dropped before any counting,
-- so a hostile page cannot fill the rate limit or the lockout.

---@type table<string, boolean>
local allowedHostNames = {}

local function loadAllowedHostNames()
    local spec = type(GetConvar) == "function" and GetConvar("orvex_studio_host", "") or ""
    local names = {}
    for name in spec:gmatch("[^,%s]+") do names[name:lower()] = true end
    return names
end

---@param header string|nil the Host header, with or without a port
---@return string|nil host lower-case host name or IP literal, nil when malformed
local function hostFromHeader(header)
    if type(header) ~= "string" then return nil end
    local value = header:lower()
    return value:match("^%[([%x:%.]+)%]:?%d*$") or value:match("^([^:%[%]]+):?%d*$")
end

local function isHostAllowed(host)
    if not host then return false end
    return host == "localhost" or ipv4ToInteger(host) ~= nil or host:find(":", 1, true) ~= nil
        or allowedHostNames[host] == true
end

-- Refused before any counting: see "Host and Fetch Metadata checks".
local function isTrustedOrigin(headers)
    if not isHostAllowed(hostFromHeader(StudioRequest.headerValue(headers, "host"))) then return false end
    local fetchSite = StudioRequest.headerValue(headers, "sec-fetch-site")
    return not (type(fetchSite) == "string" and fetchSite:lower() == "cross-site")
end

-- ─── Session lifecycle ─────────────────────────────────────────────

-- Reads both convars for a new session.
---@return string label the accepted allowlist entries, as configured
local function configure()
    local allowListLabel
    allowedAddresses, allowListLabel = loadAllowList()
    allowedHostNames = loadAllowedHostNames()
    return allowListLabel
end

-- Admits nobody until the next configure().
local function reset()
    allowedAddresses = {}
    allowedHostNames = {}
end

---@class OrvexStudioNetworkModule
local Network = {
    hostFromAddress  = hostFromAddress,
    isAddressAllowed = isAddressAllowed,
    isTrustedOrigin  = isTrustedOrigin,
    configure        = configure,
    reset            = reset,
}

OrvexStudioNetwork = Network
return Network
