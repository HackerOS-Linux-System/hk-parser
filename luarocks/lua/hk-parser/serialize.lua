local U = require("hk_parser.util")
local E = require("hk_parser.error")
local P = require("hk_parser.parser")
local V = require("hk_parser.value")

local find, rep = string.find, string.rep
local concat = table.concat

local S = {}

local function serialize_value(v)
  local t = V.type_name(v)
  if t == "string" then
    if v == "" or find(v, "[, %]\"\n]") then
      return '"' .. U.replace(v, '"', '\\"') .. '"'
    end
    return v
  elseif t == "number" then
    return U.f64_display(v)
  elseif t == "bool" then
    return v and "true" or "false"
  elseif t == "array" then
    local parts = {}
    for i = 1, #v do parts[i] = serialize_value(v[i]) end
    return "[" .. concat(parts, ", ") .. "]"
  end
  return "<map>"
end

local function serialize_map(map, level, out)
  local prefix = rep("-", level) .. " > "
  for i = 1, map.n do
    local key = map.keys[i]
    local value = map.vals[key]
    if V.is_map(value) then
      out[#out + 1] = prefix .. key .. "\n"
      serialize_map(value, level + 1, out)
    else
      out[#out + 1] = prefix .. key .. " => " .. serialize_value(value) .. "\n"
    end
  end
end

--- `.hk` text for a document (sections in order, `- > key => value` lines).
function S.serialize_hk(config)
  local out = {}
  for i = 1, config.n do
    local section = config.keys[i]
    local value = config.vals[section]
    out[#out + 1] = "[" .. section .. "]\n"
    if V.is_map(value) then serialize_map(value, 1, out) end
    out[#out + 1] = "\n"
  end
  return U.trim_end(concat(out))
end

--- Writes `serialize_hk(config)` to `path`. Returns `true` or `nil, HkError`.
function S.write_hk_file(path, config)
  local f, msg, code = io.open(path, "wb")
  if not f then return nil, E.io(P.io_message(msg, code)) end
  local ok, wmsg, wcode = f:write(S.serialize_hk(config))
  f:close()
  if not ok then return nil, E.io(P.io_message(wmsg, wcode)) end
  return true
end

return S
