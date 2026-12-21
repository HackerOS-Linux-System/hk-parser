local U = require("hk_parser.util")
local E = require("hk_parser.error")
local OMap = require("hk_parser.omap")
local V = require("hk_parser.value")

local sub, find, byte = string.sub, string.find, string.byte
local concat = table.concat

local R = {}

local function is_map(x) return getmetatable(x) == OMap end
local function is_array(x) return getmetatable(x) == V.ARRAY end

-- ─── path tokenisation ──────────────────────────────────────────────────────

-- Steps of `path`: list of { key = string, idx = {numbers} }. `multi` allows a
-- chain of `[n][m]` indices after a key (read side); otherwise only one `[n]`
-- (mutation side, where a second index is re-read as the next step).
local function scan_steps(path, multi)
  local steps, pos, n = {}, 1, #path
  while pos <= n do
    local s, e = find(path, "^[^%[%].]+", pos)
    if not s then
      pos = pos + 1
    else
      local step = { key = sub(path, s, e), idx = {} }
      pos = e + 1
      while true do
        local _, de, digits = find(path, "^%[(%d+)%]", pos)
        if not de then break end
        pos = de + 1
        local num = U.parse_usize(digits)
        if num ~= nil then step.idx[#step.idx + 1] = num end
        if not multi then break end
      end
      steps[#steps + 1] = step
    end
  end
  return steps
end

local function index_into(v, indices)
  for i = 1, #indices do
    if not is_array(v) then return nil end
    v = v[indices[i] + 1]
    if v == nil then return nil end
  end
  return v
end

--- Value at a dotted path ("section.key", "section.list[2]", "a.b[4][0]") or nil.
--- (A stored `false` is returned as `false`: compare with `== nil`.)
function R.get_value_by_path(path, config)
  local steps = scan_steps(path, true)
  local first = steps[1]
  if not first then return nil end
  local cur = config:get(first.key)
  if cur == nil then return nil end
  cur = index_into(cur, first.idx)
  if cur == nil then return nil end
  for i = 2, #steps do
    if not is_map(cur) then return nil end
    cur = cur:get(steps[i].key)
    if cur == nil then return nil end
    cur = index_into(cur, steps[i].idx)
    if cur == nil then return nil end
  end
  return cur
end

--- Map-only lookup by already-split keys (no `.`/`[]` interpretation).
function R.get_value_by_keys(config, keys)
  local first = keys[1]
  if first == nil then return nil end
  local cur = config:get(first)
  if cur == nil then return nil end
  for i = 2, #keys do
    if not is_map(cur) then return nil end
    cur = cur:get(keys[i])
    if cur == nil then return nil end
  end
  return cur
end

--- One step of a mutation path: `{ key = "list", index = 2 }` (index may be nil).
function R.seg(key, index)
  return { key = key, index = index }
end

--- Splits "a.b[2].c" into mutation steps.
function R.parse_path(path)
  local segs = {}
  for _, st in ipairs(scan_steps(path, false)) do
    segs[#segs + 1] = { key = st.key, index = st.idx[1] }
  end
  return segs
end

local function describe(segs)
  local parts = {}
  for i, s in ipairs(segs) do
    parts[i] = s.index ~= nil and (s.key .. "[" .. U.f64_display(s.index) .. "]") or s.key
  end
  return concat(parts, ".")
end

-- ─── interpolation ──────────────────────────────────────────────────────────

local function getenv(name)
  if name == "" or find(name, "=", 1, true) or find(name, "\0", 1, true) then return "" end
  local v = os.getenv(name)
  if v == nil or not U.is_valid_utf8(v) then return "" end
  return v
end

local function contains(list, x)
  for i = 1, #list do
    if list[i] == x then return true end
  end
  return false
end

local resolve_value, resolve_map

local function resolve_reference(path, top, resolved, resolving)
  if contains(resolving, path) then error(E.cyclic_reference(path), 0) end
  local raw = R.get_value_by_path(path, top)
  if raw == nil then error(E.invalid_reference(path), 0) end
  local cloned = V.clone(raw)
  resolving[#resolving + 1] = path
  cloned = resolve_value(cloned, top, resolved, resolving, path)
  resolving[#resolving] = nil
  local s, err = V.as_string(cloned)
  if s == nil then error(err, 0) end
  return s
end

-- Returns the (possibly new) value; arrays and maps are updated in place.
function resolve_value(v, top, resolved, resolving, path)
  if type(v) == "string" then
    if not find(v, "${", 1, true) then return v end
    local out, last, pos = {}, 1, 1
    while true do
      local s, e, var = find(v, "%$%{([^}]+)%}", pos)
      if not s then break end
      out[#out + 1] = sub(v, last, s - 1)
      local repl
      if sub(var, 1, 4) == "env:" then
        repl = getenv(sub(var, 5))
      else
        if contains(resolving, var) then error(E.cyclic_reference(var), 0) end
        repl = resolve_reference(var, top, resolved, resolving)
      end
      out[#out + 1] = repl
      last = e + 1
      pos = e + 1
    end
    out[#out + 1] = sub(v, last)
    return concat(out)
  elseif is_array(v) then
    for i = 1, #v do
      v[i] = resolve_value(v[i], top, resolved, resolving, path .. "[" .. (i - 1) .. "]")
    end
  elseif is_map(v) then
    resolve_map(v, top, resolved, resolving, path)
  end
  return v
end

function resolve_map(map, top, resolved, resolving, path)
  for i = 1, map.n do
    local key = map.keys[i]
    local new_path = path .. "." .. key
    if not resolved[new_path] then
      resolving[#resolving + 1] = new_path
      map.vals[key] = resolve_value(map.vals[key], top, resolved, resolving, new_path)
      resolving[#resolving] = nil
      resolved[new_path] = true
    end
  end
end

--- Expands `${section.key}` and `${env:VAR}` in place. Returns `true`, or
--- `nil, HkError` (cyclic / invalid reference). On error the document may be
--- partially expanded, like the Rust version.
function R.resolve_interpolations(config)
  return E.try(function()
    local top = V.clone(config)
    local resolved, resolving = {}, {}
    for i = 1, config.n do
      local section = config.keys[i]
      local value = config.vals[section]
      if is_map(value) then
        resolve_map(value, top, resolved, resolving, section)
      end
    end
    return true
  end)
end

-- ─── mutation ───────────────────────────────────────────────────────────────

local function set_in_map(map, segs, at, value, full)
  local seg = segs[at]
  local last = at == #segs

  if seg.index == nil and last then
    map:set(seg.key, value)
    return
  end

  if last then -- key[i] => value
    local arr = map:get(seg.key)
    if arr == nil then error(E.missing_field(describe(full)), 0) end
    if not is_array(arr) then
      error(E.type_mismatch("array", V.type_name(arr)), 0)
    end
    local i = seg.index
    if i < #arr then
      arr[i + 1] = value
    elseif i == #arr then
      arr[#arr + 1] = value
    else
      error(E.missing_field(describe(full)), 0)
    end
    return
  end

  -- descend into `key` (or `key[i]`)
  local child
  if seg.index == nil then
    child = map:get(seg.key)
    if child == nil then
      child = OMap.new()
      map:set(seg.key, child)
    end
  else
    local arr = map:get(seg.key)
    if arr == nil then error(E.missing_field(describe(full)), 0) end
    if not is_array(arr) then error(E.type_mismatch("array", V.type_name(arr)), 0) end
    child = arr[seg.index + 1]
    if child == nil then error(E.missing_field(describe(full)), 0) end
  end
  if not is_map(child) then
    error(E.type_mismatch("map", V.type_name(child)), 0)
  end
  set_in_map(child, segs, at + 1, value, full)
end

--- Sets the value at pre-split steps. Creates missing intermediate maps (never
--- arrays); an existing key keeps its position, a new key is appended.
--- Returns `true` or `nil, HkError`.
function R.set_value_by_segments(config, segs, value)
  return E.try(function()
    if #segs == 0 then error(E.invalid_reference("<empty path>"), 0) end
    if segs[1].index ~= nil then
      error(E.invalid_reference(describe(segs) .. " (a top-level section cannot be indexed)"), 0)
    end
    if #segs == 1 and not is_map(value) then
      error(E.type_mismatch("map (top-level entries are sections)", tostring(V.type_name(value))), 0)
    end
    set_in_map(config, segs, 1, value, segs)
    return true
  end)
end

--- `set_value_by_segments` for a dotted path string.
function R.set_value_by_path(config, path, value)
  return R.set_value_by_segments(config, R.parse_path(path), value)
end

local function remove_in_map(map, segs, at)
  local seg = segs[at]
  if at == #segs then
    if seg.index == nil then
      return map:remove(seg.key)
    end
    local arr = map:get(seg.key)
    if is_array(arr) and seg.index < #arr then
      return table.remove(arr, seg.index + 1)
    end
    return nil
  end
  local child = map:get(seg.key)
  if child == nil then return nil end
  if seg.index ~= nil then
    if not is_array(child) then return nil end
    child = child[seg.index + 1]
    if child == nil then return nil end
  end
  if is_map(child) then return remove_in_map(child, segs, at + 1) end
  return nil
end

--- Removes and returns the value at pre-split steps (nil if absent). Removing
--- a map key keeps the order of the others; removing `list[i]` shifts down.
--- NOTE: a removed `false` boolean is returned as `false` — use `~= nil`.
function R.remove_value_by_segments(config, segs)
  if #segs == 0 or segs[1].index ~= nil then return nil end
  return remove_in_map(config, segs, 1)
end

function R.remove_value_by_path(config, path)
  return R.remove_value_by_segments(config, R.parse_path(path))
end

return R
