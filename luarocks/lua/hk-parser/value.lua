local OMap = require("hk_parser.omap")
local E = require("hk_parser.error")
local U = require("hk_parser.util")

local V = {}

local ARRAY = { __name = "hk_parser.Array" }
V.ARRAY = ARRAY

function V.array(t)
  return setmetatable(t or {}, ARRAY)
end

function V.map()
  return OMap.new()
end

function V.is_array(x)
  return getmetatable(x) == ARRAY
end

function V.is_map(x)
  return getmetatable(x) == OMap
end

--- "string" | "number" | "bool" | "array" | "map" (nil for anything else).
function V.type_name(v)
  local t = type(v)
  if t == "string" then return "string"
  elseif t == "number" then return "number"
  elseif t == "boolean" then return "bool"
  elseif t == "table" then
    local mt = getmetatable(v)
    if mt == ARRAY then return "array" end
    if mt == OMap then return "map" end
  end
  return nil
end

--- Rust `{:?}` of an `HkValue` (used verbatim in TypeMismatch messages).
function V.debug(v)
  local t = V.type_name(v)
  if t == "string" then return "String(" .. U.str_debug(v) .. ")"
  elseif t == "number" then return "Number(" .. U.f64_debug(v) .. ")"
  elseif t == "bool" then return "Bool(" .. tostring(v) .. ")"
  elseif t == "array" then
    local parts = {}
    for i = 1, #v do parts[i] = V.debug(v[i]) end
    return "Array([" .. table.concat(parts, ", ") .. "])"
  else
    local parts = {}
    for i = 1, v.n do
      local k = v.keys[i]
      parts[i] = U.str_debug(k) .. ": " .. V.debug(v.vals[k])
    end
    return "Map({" .. table.concat(parts, ", ") .. "})"
  end
end

--- Deep copy.
function V.clone(v)
  local t = V.type_name(v)
  if t == "array" then
    local c = {}
    for i = 1, #v do c[i] = V.clone(v[i]) end
    return setmetatable(c, ARRAY)
  elseif t == "map" then
    local c = OMap.new()
    for i = 1, v.n do
      local k = v.keys[i]
      c:set(k, V.clone(v.vals[k]))
    end
    return c
  end
  return v
end

-- ─── typed accessors (each returns value, or nil + HkError) ─────────────────

local function mismatch(expected, v)
  return nil, E.type_mismatch(expected, V.debug(v))
end

function V.as_string(v)
  local t = type(v)
  if t == "string" then return v end
  if t == "number" then return U.f64_display(v) end
  if t == "boolean" then return tostring(v) end
  return mismatch("string", v)
end

function V.as_number(v)
  if type(v) == "number" then return v end
  return mismatch("number", v)
end

function V.as_bool(v)
  if type(v) == "boolean" then return v end
  return mismatch("bool", v)
end

function V.as_array(v)
  if getmetatable(v) == ARRAY then return v end
  return mismatch("array", v)
end

function V.as_map(v)
  if getmetatable(v) == OMap then return v end
  return mismatch("map", v)
end

return V
