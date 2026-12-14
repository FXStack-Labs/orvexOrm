-- lib/studio.lua
-- OrvexORM Studio — web database browser, 100% Lua, zero dependencies.
-- Uses FiveM's built-in HTTP handler and the ORM adapter (bundled driver) for queries.
-- Commands: orvexstudio / orvexstudio stop
-- The Studio is served by the resource HTTP handler, so it listens on the server port.
-- This file is the request pipeline; its building blocks live in lib/studio/.

local Errors         = OrvexErrors or require("utils.errors")
local StudioJson     = OrvexStudioJson or require("lib.studio.json")
local StudioRequest  = OrvexStudioRequest or require("lib.studio.request")
local StudioResponse = OrvexStudioResponse or require("lib.studio.response")
local Token          = OrvexStudioToken or require("lib.studio.token")
local Limits         = OrvexStudioLimits or require("lib.studio.limits")
local Network        = OrvexStudioNetwork or require("lib.studio.network")
local Api            = OrvexStudioApi or require("lib.studio.api")
local Session        = OrvexStudioSession or require("lib.studio.session")
local Command        = OrvexStudioCommand or require("lib.studio.command")

local sendError = StudioResponse.sendError
local requestRejection = StudioResponse.requestRejection
local isSuppliedToken = StudioRequest.isSuppliedToken

local PAGE_METHODS = { "GET", "HEAD" }

-- ─── API dispatch ──────────────────────────────────────────────────

local function respondToApi(res, handler, request, context)
    local stack
    local ok, result = xpcall(function() return handler(request.tableName, request.params, request.body) end, function(thrown)
        stack = debug and debug.traceback and debug.traceback("", 2) or nil
        return thrown
    end)
    if ok then return StudioResponse.sendJson(res, 200, result, context.correlationId) end
    context.stack = stack
    sendError(res, result, context)
end

local function serveApi(req, res, path, params, context)
    local route, tableName = Api.findRoute(path)
    if not route then return sendError(res, Errors.new("NOT_FOUND", "Unknown Studio route"), context) end
    local handler = route.methods[context.method]
    if not handler then return StudioResponse.sendMethodNotAllowed(res, Api.allowedMethods(route), context.correlationId) end
    if not StudioRequest.hasRequestBody(context.method) then
        return respondToApi(res, handler, { tableName = tableName, params = params }, context)
    end

    -- The token was verified before: an unauthenticated body is never read.
    StudioRequest.readRequestBody(req, function(rawBody)
        local body = StudioJson.decode(rawBody)
        if rawBody ~= "" and body == nil then
            return sendError(res, requestRejection(400, "MALFORMED_JSON", "Malformed JSON body"), context)
        end
        respondToApi(res, handler, { tableName = tableName, params = params, body = body }, context)
    end, function()
        sendError(res, requestRejection(413, "BODY_TOO_LARGE", "Studio request body exceeds the size limit"), context)
    end)
end

-- ─── Rejections ────────────────────────────────────────────────────

-- A 429 context: logged once (`quiet` for the repeats), with the Retry-After seconds.
local function rateLimitedContext(context, quiet, retryAfter)
    return { correlationId = context.correlationId, route = context.route, method = context.method,
        quiet = quiet, retryAfter = retryAfter }
end

-- The lockout refuses every request, the valid token included: answering a
-- right guess differently would let the guesser go on past the lockout.
---@return boolean rejected true when a 429 was sent
local function rejectLockedOut(res, address, context)
    if not Limits.isLockedOut(address) then return false end
    sendError(res, Errors.new("RATE_LIMITED", "Studio token lockout"), rateLimitedContext(context,
        not Limits.claimLockoutReport(address), Limits.lockoutSecondsLeft(address)))
    return true
end

-- Throttles apply to unauthenticated requests only, so token-less requests
-- from a hostile page cannot shut a valid token out.
---@return boolean rejected true when a 429 was sent
local function rejectThrottled(res, address, context, queryTokenSupplied)
    local exceeded, firstRateRejection = Limits.exceedsRequestLimit(address)
    if exceeded then
        sendError(res, Errors.new("RATE_LIMITED", "Studio request rate exceeded"), rateLimitedContext(context,
            not firstRateRejection, Limits.requestWindowSecondsLeft(address)))
        return true
    end
    if queryTokenSupplied and Limits.isQueryTokenThrottled(address) then
        sendError(res, Errors.new("RATE_LIMITED", "Studio query-string token throttled"), rateLimitedContext(context,
            true, Limits.queryTokenWindowSecondsLeft(address)))
        return true
    end
    return false
end

local function rejectToken(res, address, context, token, fromHeader)
    if isSuppliedToken(token) then
        if fromHeader then Limits.registerFailure(address) else Limits.registerQueryTokenFailure(address) end
    end
    sendError(res, Errors.new("FORBIDDEN", "Invalid or missing Studio token"), context)
end

-- ─── HTTP Handler ──────────────────────────────────────────────────

local function handleRequest(req, res)
    if not Session.isActive() then return StudioResponse.sendSilentNotFound(res) end
    local address = Network.hostFromAddress(req.address)
    if not Network.isAddressAllowed(address) or not Network.isTrustedOrigin(req.headers or {}) then
        return StudioResponse.sendSilentNotFound(res)
    end

    local method = req.method or "GET"
    local path, params = StudioRequest.parseRequestPath(req.path or "/")
    local context = { correlationId = StudioRequest.correlationIdFrom(req), route = path or "[oversized]", method = method }
    local token, fromHeader = nil, false
    if path then token, fromHeader = StudioRequest.requestTokenFrom(req, path, params) end
    if rejectLockedOut(res, address, context) then return end
    local queryTokenSupplied = not fromHeader and isSuppliedToken(token)
    -- A throttled query-string token is refused even when right, or the
    -- answer would still tell a valid token from a wrong one.
    local authenticated = Token.constantTimeEquals(token, Session.token())
        and not (queryTokenSupplied and Limits.isQueryTokenThrottled(address))
    if not authenticated and rejectThrottled(res, address, context, queryTokenSupplied) then
        -- A header guess still counts, or filling the rate limit first would
        -- keep the lockout from ever engaging.
        if fromHeader and isSuppliedToken(token) then Limits.registerFailure(address) end
        return
    end

    if not path then
        return sendError(res, requestRejection(414, "URI_TOO_LONG", "Request path exceeds the size limit"), context)
    end
    if Session.hasExpired() then
        Session.expire()
        return sendError(res, Errors.new("AUTHENTICATION_REQUIRED", "Studio token expired"), context)
    end
    if not authenticated then return rejectToken(res, address, context, token, fromHeader) end
    Limits.clearFailures(address)

    if not StudioRequest.isPageRoute(path) then return serveApi(req, res, path, params, context) end
    if not StudioRequest.isPageMethod(method) then
        return StudioResponse.sendMethodNotAllowed(res, PAGE_METHODS, context.correlationId)
    end
    StudioResponse.sendStudioPage(res)
end

-- ─── Register HTTP handler and console command ─────────────────────

SetHttpHandler(handleRequest)
RegisterCommand("orvexstudio", Command.run, true)
