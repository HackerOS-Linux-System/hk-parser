local U = require("hk_parser.util")
local E = require("hk_parser.error")
local OMap = require("hk_parser.omap")
local V = require("hk_parser.value")
local P = require("hk_parser.parser")
local R = require("hk_parser.resolve")
local S = require("hk_parser.serialize")

local type, tostring, tonumber, pairs, ipairs = type, tostring, tonumber, pairs, ipairs
local setmetatable, getmetatable, error = setmetatable, getmetatable, error
local floor, huge = math.floor, math.huge
local mtype = math.type
local tointeger = math.tointeger
local rawlen = rawlen or function(t) return #t end

local core = { version = "4.0.0" }

--- Hard stop for Lua -> `.hk` conversion so a self-referencing table yields
--- an error instead of a stack overflow.
local MAX_DEPTH = 128
--- 2^53: above it numbers stay floats.
local MAX_SAFE_INT = 9007199254740992.0

local Config = {}
Config.__index = Config
Config.__name = "hk_parser.core.Config"

local function wrap(cfg)
  return setmetatable({ cfg = cfg }, Config)
end

-- ─── path argument ──────────────────────────────────────────────────────────

-- { dotted = "a.b[0]" } or { keys = { "a", "b" } }
local function path_arg(value)
  local t = type(value)
  if t == "string" then
    return { dotted = U.lossy(value) }
  elseif t == "table" then
    local keys = {}
    local i = 1
    while value[i] ~= nil do
      local item = value[i]
      local it = type(item)
      if it == "string" then
        keys[i] = U.lossy(item)
      elseif it == "number" then
        keys[i] = tostring(item)
      else
        error("path list item #" .. i .. " must be a string, got " .. it, 3)
      end
      i = i + 1
    end
    return { keys = keys }
  end
  error('path must be a string ("a.b[0]") or a list of keys ({"a", "b"}), got ' .. t, 3)
end

local function path_display(p)
  if p.dotted then return p.dotted end
  return table.concat(p.keys, ".")
end

local function path_segments(p)
  if p.dotted then return R.parse_path(p.dotted) end
  local segs = {}
  for i, k in ipairs(p.keys) do segs[i] = R.seg(k) end
  return segs
end

local function path_is_root(p)
  if p.dotted then return p.dotted == "" end
  return #p.keys == 0
end

local function lookup(cfg, p)
  if p.dotted then
    if p.dotted ~= "" then return R.get_value_by_path(p.dotted, cfg) end
  elseif #p.keys > 0 then
    return R.get_value_by_keys(cfg, p.keys)
  end
  return nil
end

-- the map at `p` — the document root for nil / "" / {}
local function map_at(cfg, p)
  if p == nil or path_is_root(p) then return cfg end
  local v = lookup(cfg, p)
  if v ~= nil and V.is_map(v) then return v end
  return nil
end

-- ─── HkValue <-> Lua ────────────────────────────────────────────────────────

local function number_to_lua(n)
  if n == n and n ~= huge and n ~= -huge and n == floor(n) and n > -MAX_SAFE_INT and n < MAX_SAFE_INT then
    if tointeger then return tointeger(n) end
    return n == 0 and 0 or n
  end
  return n
end

local hk_to_lua

local function map_to_lua(m)
  local t = {}
  for i = 1, m.n do
    local k = m.keys[i]
    t[k] = hk_to_lua(m.vals[k])
  end
  return t
end

function hk_to_lua(v)
  local t = V.type_name(v)
  if t == "number" then return number_to_lua(v) end
  if t == "array" then
    local out = {}
    for i = 1, #v do out[i] = hk_to_lua(v[i]) end
    return out
  end
  if t == "map" then return map_to_lua(v) end
  return v
end

local function is_integer_key(k, n)
  return type(k) == "number" and k == floor(k) and k >= 1 and k <= n
end

-- true when `t` is exactly the sequence 1..n with no other keys
local function is_sequence(t)
  local n = rawlen(t)
  local count = 0
  for k in pairs(t) do
    if is_integer_key(k, n) then count = count + 1 else return false end
  end
  return count == n
end

local lua_to_hk

local function table_to_map(t, depth)
  local entries = {}
  for k, v in pairs(t) do
    if type(k) ~= "string" then
      return nil, "map keys must be strings, found a " .. type(k) .. " key (mixed or sparse array?)"
    end
    local hv, err = lua_to_hk(v, depth + 1)
    if hv == nil then return nil, err end
    entries[#entries + 1] = { U.lossy(k), hv }
  end
  table.sort(entries, function(a, b) return U.bytes_lt(a[1], b[1]) end)
  local m = OMap.new()
  for _, e in ipairs(entries) do m:set(e[1], e[2]) end
  return m
end

local function table_to_hk(t, depth)
  if is_sequence(t) then
    local items = {}
    for i = 1, rawlen(t) do
      local hv, err = lua_to_hk(t[i], depth + 1)
      if hv == nil then return nil, err end
      items[i] = hv
    end
    return V.array(items)
  end
  return table_to_map(t, depth)
end

-- returns the HkValue, or nil + message
function lua_to_hk(v, depth)
  if depth > MAX_DEPTH then
    return nil, "table nesting deeper than " .. MAX_DEPTH .. " levels (cyclic table?)"
  end
  local t = type(v)
  if t == "boolean" then return v end
  if t == "number" then
    if v ~= v or v == huge or v == -huge then
      return nil, "NaN and infinity cannot be stored in a .hk file"
    end
    return v + 0.0
  end
  if t == "string" then return U.lossy(v) end
  if t == "table" then return table_to_hk(v, depth) end
  return nil, "cannot store a Lua " .. t .. " in a .hk file"
end

-- top level: every entry must be a table (a section)
local function table_to_config(t)
  local entries = {}
  for k, v in pairs(t) do
    if type(k) ~= "string" then
      return nil, "section names must be strings, found a " .. type(k) .. " key"
    end
    if type(v) ~= "table" then
      return nil, "section '" .. k .. "' must be a table, found " .. type(v)
    end
    entries[#entries + 1] = { U.lossy(k), v }
  end
  table.sort(entries, function(a, b) return U.bytes_lt(a[1], b[1]) end)
  local cfg = OMap.new()
  for _, e in ipairs(entries) do
    local name, section = e[1], e[2]
    if rawlen(section) > 0 and is_sequence(section) then
      return nil, "section '" .. name .. "' must be a map, found an array"
    end
    local m, err = table_to_map(section, 1)
    if m == nil then return nil, err end
    cfg:set(name, m)
  end
  return cfg
end

-- ─── error reporting ────────────────────────────────────────────────────────

local function error_info(e, source)
  local t = { kind = e.kind, message = e.display }
  if e.variant == "Parse" then
    t.line = e.line
    t.column = e.column
    t.detail = e.message
    if source then t.rendered = E.render(e, source) end
  end
  return t
end

-- nil, message, info
local function fail(e, source)
  return nil, e.display, error_info(e, source)
end

local function fail_msg(kind, message)
  return nil, message, { kind = kind, message = message }
end

local function fail_at(p, e)
  return fail_msg(e.kind, path_display(p) .. ": " .. e.display)
end

-- ─── argument coercions (what mlua's FromLua did) ───────────────────────────

local function opt_string(v, what)
  if v == nil then return nil end
  local t = type(v)
  if t == "string" then return v end
  if t == "number" then return tostring(v) end
  error("bad argument (" .. what .. " expected string, got " .. t .. ")", 3)
end

local function opt_number(v, what)
  if v == nil then return nil end
  local n = tonumber(v)
  if type(v) == "number" or (type(v) == "string" and n ~= nil) then return n + 0.0 end
  error("bad argument (" .. what .. " expected number, got " .. type(v) .. ")", 3)
end

local function opt_bool(v)
  if v == nil then return nil end
  return v ~= false
end

local function wants_resolve(opts)
  if opts == nil then return false end
  local v = opts.resolve
  return v ~= nil and v ~= false
end

-- ─── methods ────────────────────────────────────────────────────────────────

-- cfg:get(path [, default]) -> value | default | nil
function Config:get(path, default)
  local p = path_arg(path)
  local v = lookup(self.cfg, p)
  if v == nil then return default end
  return hk_to_lua(v)
end

function Config:has(path)
  return lookup(self.cfg, path_arg(path)) ~= nil
end

-- cfg:get_string(path [, default]) -> string | default | nil | nil, msg, info
function Config:get_string(path, default)
  local p = path_arg(path)
  local d = opt_string(default, "default")
  local v = lookup(self.cfg, p)
  if v == nil then return d end
  local s, err = V.as_string(v)
  if s == nil then return fail_at(p, err) end
  return s
end

function Config:get_number(path, default)
  local p = path_arg(path)
  local d = opt_number(default, "default")
  local v = lookup(self.cfg, p)
  if v == nil then
    if d == nil then return nil end
    return number_to_lua(d)
  end
  local n, err = V.as_number(v)
  if n == nil then return fail_at(p, err) end
  return number_to_lua(n)
end

function Config:get_bool(path, default)
  local p = path_arg(path)
  local d = opt_bool(default)
  local v = lookup(self.cfg, p)
  if v == nil then return d end
  local b, err = V.as_bool(v)
  if b == nil then return fail_at(p, err) end
  return b
end

-- "string" | "number" | "bool" | "array" | "map" | nil
function Config:type_of(path)
  local v = lookup(self.cfg, path_arg(path))
  if v == nil then return nil end
  return V.type_name(v)
end

-- cfg:len([path]) -> key count of a map / element count of an array | nil
function Config:len(path)
  local p = path ~= nil and path_arg(path) or nil
  local m = map_at(self.cfg, p)
  if m then return m.n end
  if p then
    local v = lookup(self.cfg, p)
    if v ~= nil and V.is_array(v) then return #v end
  end
  return nil
end

-- cfg:keys([path]) -> { "key", ... } in file order | nil
function Config:keys(path)
  local p = path ~= nil and path_arg(path) or nil
  local m = map_at(self.cfg, p)
  if not m then return nil end
  local out = {}
  for i = 1, m.n do out[i] = m.keys[i] end
  return out
end

function Config:to_table()
  return map_to_lua(self.cfg)
end

function Config:serialize()
  return S.serialize_hk(self.cfg)
end

-- cfg:write_file(path) -> true | nil, msg, info
function Config:write_file(path)
  local ok, err = S.write_hk_file(U.lossy(path), self.cfg)
  if not ok then return fail(err) end
  return true
end

function Config:clone()
  return wrap(V.clone(self.cfg))
end

-- cfg:resolve() -> cfg | nil, msg, info   (expands ${...} in place)
function Config:resolve()
  local ok, err = R.resolve_interpolations(self.cfg)
  if not ok then return fail(err) end
  return self
end

-- cfg:set(path, value) -> cfg | nil, msg, info   (value == nil deletes)
function Config:set(path, value)
  local p = path_arg(path)
  local segs = path_segments(p)
  if value == nil then
    R.remove_value_by_segments(self.cfg, segs)
    return self
  end
  local hv, msg = lua_to_hk(value, 0)
  if hv == nil then return fail_msg("type", path_display(p) .. ": " .. msg) end
  local ok, err = R.set_value_by_segments(self.cfg, segs, hv)
  if not ok then return fail_msg(err.kind, path_display(p) .. ": " .. err.display) end
  return self
end

-- cfg:delete(path) -> boolean (whether something was removed)
function Config:delete(path)
  return R.remove_value_by_segments(self.cfg, path_segments(path_arg(path))) ~= nil
end

Config.__tostring = Config.serialize
Config.__len = function(self) return self.cfg.n end

-- ─── module functions ───────────────────────────────────────────────────────

local function finish(cfg, err, resolve, source)
  if cfg == nil then return fail(err, source) end
  if resolve then
    local ok, rerr = R.resolve_interpolations(cfg)
    if not ok then return fail(rerr, source) end
  end
  return wrap(cfg)
end

function core.parse(text, opts)
  if type(text) ~= "string" then
    error("bad argument #1 to 'parse' (string expected, got " .. type(text) .. ")", 2)
  end
  text = U.lossy(text)
  local cfg, err = P.parse_hk(text)
  return finish(cfg, err, wants_resolve(opts), text)
end

function core.parse_file(path, opts)
  if type(path) ~= "string" then
    error("bad argument #1 to 'parse_file' (string expected, got " .. type(path) .. ")", 2)
  end
  path = U.lossy(path)
  local cfg, err = P.load_hk_file(path)
  local source
  if cfg == nil and err.variant == "Parse" then
    -- best effort: re-read so a parse error can carry a source snippet
    local raw = P.read_file(path)
    if raw ~= nil and U.is_valid_utf8(raw) then source = raw end
  end
  return finish(cfg, err, wants_resolve(opts), source)
end

function core.new()
  return wrap(OMap.new())
end

function core.from_table(t)
  if type(t) ~= "table" then
    error("bad argument #1 to 'from_table' (table expected, got " .. type(t) .. ")", 2)
  end
  local cfg, msg = table_to_config(t)
  if cfg == nil then return fail_msg("type", msg) end
  return wrap(cfg)
end

return core
