-- lib/studio/response.lua
-- Writing a Studio HTTP response: security headers, Content-Security-Policy,
-- JSON payloads, errors (logged through the Logger) and the HTML page.

local Errors     = OrvexErrors or require("utils.errors")
local Logger     = OrvexLogger or require("utils.logger")
local StudioJson = OrvexStudioJson or require("lib.studio.json")
local Token      = OrvexStudioToken or require("lib.studio.token")

-- ─── Headers ───────────────────────────────────────────────────────

-- Every Studio response carries these headers; each responder adds its own.
---@param extra table<string, string>
---@return table<string, string> headers a new table, `extra` is not modified
local function securityHeaders(extra)
    local headers = {
        ["Cache-Control"] = "no-store",
        ["X-Content-Type-Options"] = "nosniff",
        ["X-Frame-Options"] = "DENY",
        ["Referrer-Policy"] = "no-referrer",
        ["Cross-Origin-Resource-Policy"] = "same-origin",
        ["Cross-Origin-Opener-Policy"] = "same-origin",
        ["Permissions-Policy"] = "camera=(), microphone=(), geolocation=()",
    }
    for name, value in pairs(extra) do headers[name] = value end
    return headers
end

-- Responses that are not the page must never run or embed anything.
local DENY_ALL_CSP = "default-src 'none'; frame-ancestors 'none'"

local function contentSecurityPolicy(nonce)
    return table.concat({
        "default-src 'none'",
        "connect-src 'self'",
        "img-src 'self' data:",
        ("style-src 'nonce-%s'"):format(nonce),
        ("script-src 'nonce-%s'"):format(nonce),
        "frame-ancestors 'none'",
        "base-uri 'none'",
        "form-action 'none'",
    }, "; ")
end

-- ─── JSON and errors ───────────────────────────────────────────────

---@param extraHeaders table<string, string>|nil
local function sendJson(res, status, payload, correlationId, extraHeaders)
    local headers = {
        ["Content-Type"] = "application/json; charset=utf-8",
        ["Content-Security-Policy"] = DENY_ALL_CSP,
        ["X-Correlation-Id"] = correlationId,
    }
    for name, value in pairs(extraHeaders or {}) do headers[name] = value end
    res.writeHead(status, securityHeaders(headers))
    res.send(StudioJson.encode(payload))
end

---@param allowedMethods string[] sorted method names for the Allow header
local function sendMethodNotAllowed(res, allowedMethods, correlationId)
    local payload = { success = false, error = {
        code = "METHOD_NOT_ALLOWED",
        message = "This action is not available here.",
        retryable = false,
    } }
    sendJson(res, 405, payload, correlationId, { Allow = table.concat(allowedMethods, ", ") })
end

local function logError(appError, errorId, context)
    local logContext = {
        errorId = errorId,
        correlationId = context.correlationId,
        errorCode = appError.code,
        route = context.route,
        method = context.method,
        technicalMessage = appError.technicalMessage,
        stack = context.stack,
    }
    if appError.level == "error" then Logger.error("Studio request failed", logContext)
    elseif appError.level == "warn" then Logger.warn("Studio request rejected", logContext) end
end

-- A request the Studio cannot read (malformed JSON, oversized body or path):
-- the catalogue's VALIDATION_ERROR with the HTTP status that names the
-- problem (400, 413, 414) and a stable `reason` for the page.
---@param status integer
---@param reason string
---@param technicalMessage string
local function requestRejection(status, reason, technicalMessage)
    local appError = Errors.new("VALIDATION_ERROR", technicalMessage)
    local rejection = { status = status, reason = reason }
    for field, value in pairs(appError) do
        if rejection[field] == nil then rejection[field] = value end
    end
    return rejection
end

---@param context { correlationId: string, route: string, method: string, quiet: boolean|nil, stack: string|nil, retryAfter: integer|nil }
local function sendError(res, thrown, context)
    local appError = Errors.normalize(thrown)
    local errorId = appError.status >= 500 and Errors.generateId("ERR") or nil
    if not context.quiet then logError(appError, errorId, context) end
    local extraHeaders = context.retryAfter and { ["Retry-After"] = tostring(context.retryAfter) } or nil
    sendJson(res, appError.status, Errors.toResponse(appError, errorId), context.correlationId, extraHeaders)
end

-- Inactive Studio and refused addresses: reveal nothing and log nothing,
-- so the public game port cannot be used to flood the console.
local function sendSilentNotFound(res)
    res.writeHead(404, securityHeaders({
        ["Content-Type"] = "text/plain; charset=utf-8",
        ["Content-Security-Policy"] = DENY_ALL_CSP,
    }))
    res.send("Not Found")
end

-- ─── Page ──────────────────────────────────────────────────────────

local function getStudioHTML()
    local resourcePath = GetResourcePath(GetCurrentResourceName())
    local f = io.open(resourcePath .. "/studio.html", "r")
    if f then
        local content = f:read("*a")
        f:close()
        return content
    end
    return "<html><body><h1>OrvexORM Studio</h1><p>studio.html not found</p></body></html>"
end

local function sendStudioPage(res)
    local nonce = Token.generateNonce()
    res.writeHead(200, securityHeaders({
        ["Content-Type"] = "text/html; charset=utf-8",
        ["Content-Security-Policy"] = contentSecurityPolicy(nonce),
    }))
    res.send((getStudioHTML():gsub("{{NONCE}}", nonce)))
end

---@class OrvexStudioResponseModule
local StudioResponse = {
    sendJson             = sendJson,
    sendMethodNotAllowed = sendMethodNotAllowed,
    sendError            = sendError,
    requestRejection     = requestRejection,
    sendSilentNotFound   = sendSilentNotFound,
    sendStudioPage       = sendStudioPage,
}

OrvexStudioResponse = StudioResponse
return StudioResponse
