-- utils/bound_values.lua
-- Values the driver binds as data: where values, write values and raw params, and the
-- ORM.binary() marker. Raw bytes do not survive the FiveM bridge, so a binary value
-- travels as { __orvex_b64 = "<base64>" } (database/result.lua encodes it). The core only
-- accepts a marker that ORM.binary() built in this Lua state: each one is registered in
-- a weak-keyed set, as ORM.op markers are. A client's net-event argument decoded from
-- msgpack or JSON can have the same shape but is never registered, so it cannot pass a
-- `string` field's validation nor reach a text column as raw bytes. Only the wire decoder
-- reads the shape alone (isWireBinary).

local Helpers = OrvexHelpers or require("utils.helpers")

local type = type

---@class OrvexBoundValues
local BoundValues = {}

-- ─── Bindable values ──────────────────────────────────────────────

--- What a bound where value must be: anything else (a table a client sent,
--- a function...) would be formatted by the driver, not compared as data.
---@param value any
---@return boolean ok
---@return string|nil problem
local function checkBindable(value)
    local kind = type(value)
    if kind == "string" or kind == "boolean" then return true end
    if kind == "number" then
        if not Helpers.isFiniteNumber(value) then return false, "a finite number" end
        return true
    end
    return false, "a string, number or boolean"
end

--- A string, boolean or finite number: a value the driver binds as data.
---@param value any
---@return boolean
function BoundValues.isBindable(value)
    return (checkBindable(value))
end

--- Raises unless `value` can be bound as a where parameter. ORM.NULL gets
--- its own message: it is a write value, never a bound parameter.
---@param value any
---@param label string what the value is, e.g. "where('identifier')"
function BoundValues.ensureBindable(value, label)
    -- Messages are formatted only on failure: this runs for every bound value.
    if Helpers.isNull(value) then
        Helpers.raise(("%s: ORM.NULL is only a write value; use whereNull() in a where, or write NULL in raw SQL")
            :format(label))
    end
    local ok, expected = checkBindable(value)
    if ok then return end
    Helpers.raise(("%s: the value must be %s, got %s"):format(label, expected, type(value)))
end

-- ─── Binary markers ───────────────────────────────────────────────

--- Key of the ORM.binary() marker on the wire (driver/src/fivem/params.ts).
BoundValues.BINARY_KEY = "__orvex_b64"

--- Markers built by BoundValues.binary: a client cannot add a table to this set.
local binaryMarkers = setmetatable({}, { __mode = "k" })

--- A registered binary marker holding `base64`.
---@param base64 string
---@return table
function BoundValues.binary(base64)
    Helpers.ensure(type(base64) == "string", "binary(): the base64 text must be a string")
    local marker = { [BoundValues.BINARY_KEY] = base64 }
    binaryMarkers[marker] = true
    return marker
end

--- Whether `value` is an ORM.binary() marker built in this Lua state.
---@param value any
---@return boolean
function BoundValues.isBinary(value)
    return binaryMarkers[value] == true
end

--- Whether `value` has the wire shape of a binary value: a table holding only the base64
--- text. Only for what the driver sends back; the core accepts registered markers only.
---@param value any
---@return boolean
function BoundValues.isWireBinary(value)
    if type(value) ~= "table" or type(value[BoundValues.BINARY_KEY]) ~= "string" then return false end
    return next(value, (next(value))) == nil
end

--- Raises unless `value` can be written: a bindable value or an ORM.binary() marker.
---@param value any
---@param label string
function BoundValues.ensureWritable(value, label)
    if BoundValues.isBinary(value) then return end
    BoundValues.ensureBindable(value, label)
end

-- ─── Raw params ───────────────────────────────────────────────────

--- Named parameters (@name) were a 1.x feature; the driver only binds `?` (plan 2.0 §8.7).
BoundValues.NAMED_PARAMS_REFUSED = "named parameters (@name) are not supported in OrvexORM 2.0: "
    .. "use ? placeholders and a params array (see the 2.0 migration guide)"

--- Raises unless every value of a raw statement's params is bindable (or an
--- ORM.binary() marker) and the params form an array without nil hole:
--- `{ 1, nil, 3 }` would leave more placeholders than bound values and shift
--- every later parameter. Named params (`{ ["@id"] = 1 }`) are refused.
---@param params any
---@param label string what the params belong to, e.g. "whereRaw()"
---@return any[] params
function BoundValues.ensureBindableParams(params, label)
    Helpers.ensure(type(params) == "table",
        ("%s: params must be a table, got %s"):format(label, type(params)))
    local count, highest = 0, 0
    for key, value in pairs(params) do
        -- Labels are formatted only on failure: this runs for every param.
        if math.type(key) ~= "integer" or key < 1 then
            Helpers.raise(("%s: %s"):format(label, BoundValues.NAMED_PARAMS_REFUSED))
        end
        if not (BoundValues.isBinary(value) or checkBindable(value)) then
            BoundValues.ensureWritable(value, ("%s param %s"):format(label, tostring(key)))
        end
        count = count + 1
        if key > highest then highest = key end
    end
    Helpers.ensure(count == highest, ("%s: the params array has a nil hole"):format(label))
    return params
end

OrvexBoundValues = BoundValues
return BoundValues
