local U = require("hk_parser.util")
local E = require("hk_parser.error")
local OMap = require("hk_parser.omap")
local V = require("hk_parser.value")

local byte, sub, find, format = string.byte, string.sub, string.find, string.format
local concat = table.concat
local trim, trim_start = U.trim, U.trim_start

local P = {}

local function fail(line, column, message)
  error(E.parse(line, column, message), 0)
end

-- ─── bracket bookkeeping ────────────────────────────────────────────────────

-- Feeds `s` through the `[`/`]` counter (ignoring brackets inside "quotes",
-- honouring `\` escapes inside quotes). `st` = { depth, in_quotes, escape }.
local function scan(st, s)
  local depth, in_quotes, escape = st.depth, st.in_quotes, st.escape
  for i = 1, #s do
    local c = byte(s, i)
    if escape then
      escape = false
    elseif c == 92 and in_quotes then
      escape = true
    elseif c == 34 then
      in_quotes = not in_quotes
    elseif c == 91 and not in_quotes then
      depth = depth + 1
    elseif c == 93 and not in_quotes then
      depth = depth - 1
    end
  end
  st.depth, st.in_quotes, st.escape = depth, in_quotes, escape
end

--- Net count of `[` minus `]` outside of quoted strings.
local function net_bracket_depth(s)
  local st = { depth = 0, in_quotes = false, escape = false }
  scan(st, s)
  return st.depth
end

-- ─── values ─────────────────────────────────────────────────────────────────

local parse_value

local function parse_simple_value(s, line, column)
  s = trim(s)
  if s == "" then fail(line, column, "Empty value") end

  local low = s:lower()
  if low == "true" then return true end
  if low == "false" then return false end

  local n = U.parse_f64(s)
  if n ~= nil then return n end

  if #s >= 2 and byte(s, 1) == 34 and byte(s, #s) == 34 then
    local inner = sub(s, 2, #s - 1)
    if not find(inner, "\\", 1, true) then return inner end
    local out, i, len = {}, 1, #inner
    while i <= len do
      local c = byte(inner, i)
      if c == 92 then
        i = i + 1
        if i <= len then
          local nx = byte(inner, i)
          if nx == 110 then out[#out + 1] = "\n"
          elseif nx == 114 then out[#out + 1] = "\r"
          elseif nx == 116 then out[#out + 1] = "\t"
          else out[#out + 1] = sub(inner, i, i) end
        end
      else
        out[#out + 1] = sub(inner, i, i)
      end
      i = i + 1
    end
    return concat(out)
  end
  return s
end

--- Parses the text strictly between an array's outer `[` and `]`.
local function parse_array_inner(inner, line, column)
  local items = {}
  local in_quotes, escape, depth = false, false, 0
  local start = 1

  local function flush(stop)
    local t = trim(sub(inner, start, stop))
    if byte(t, -1) == 44 then t = trim(sub(t, 1, #t - 1)) end
    if t ~= "" and byte(t, 1) ~= 33 then
      items[#items + 1] = parse_value(t, line, column)
    end
  end

  for i = 1, #inner do
    local c = byte(inner, i)
    if escape then
      escape = false
    elseif c == 92 and in_quotes then
      escape = true
    elseif c == 34 then
      in_quotes = not in_quotes
    elseif c == 91 and not in_quotes then
      depth = depth + 1
    elseif c == 93 and not in_quotes then
      depth = depth - 1
    elseif (c == 44 or c == 10) and not in_quotes and depth == 0 then
      flush(i - 1)
      start = i + 1
    end
  end
  flush(#inner)
  return V.array(items)
end

function parse_value(s, line, column)
  s = trim(s)
  if s == "" then fail(line, column, "Empty value") end
  if byte(s, 1) == 91 and byte(s, #s) == 93 and net_bracket_depth(s) == 0 then
    return parse_array_inner(sub(s, 2, #s - 1), line, column)
  end
  return parse_simple_value(s, line, column)
end

-- ─── keys ───────────────────────────────────────────────────────────────────

local function unquote_key(s)
  s = trim(s)
  if #s >= 2 and byte(s, 1) == 34 and byte(s, #s) == 34 then
    return U.replace(sub(s, 2, #s - 1), '\\"', '"')
  end
  return s
end

local function insert_nested(map, keys, value)
  local cur = map
  for i = 1, #keys - 1 do
    local key = keys[i]
    local entry = cur:get(key)
    if entry == nil then
      entry = OMap.new()
      cur:set(key, entry)
    end
    if getmetatable(entry) == OMap then
      cur = entry
    else
      error(E.key_conflict(key), 0)
    end
  end
  cur:set(keys[#keys], value)
end

-- Dotted keys nest (`a.b.c`); keys that start/end with a dot stay literal.
local function insert_key(map, key, value)
  if find(key, ".", 1, true) and byte(key, 1) ~= 46 and byte(key, -1) ~= 46 then
    insert_nested(map, U.split(key, "."), value)
  else
    if map:has(key) then error(E.key_conflict(key), 0) end
    map:set(key, value)
  end
end

-- ─── maps ───────────────────────────────────────────────────────────────────

-- Parses lines[lo..hi] (1-based == file line numbers) at nesting `level`.
local function parse_map(level, lines, lo, hi)
  local map = OMap.new()
  local k = lo

  while k <= hi do
    local trimmed = trim_start(lines[k])
    if trimmed == "" or byte(trimmed, 1) == 33 then
      k = k + 1
    else
      local _, dash_end = find(trimmed, "^-+")
      local dash_count = dash_end or 0
      if dash_count == 0 then fail(k, 1, "Expected key or map header") end
      if dash_count < level then break end
      if dash_count > level then
        fail(k, 1, format(
          'Inconsistent nesting level: expected %d dash(es) ("%s") at this depth, found %d ("%s"). Nesting must increase by exactly one dash per level.',
          level, string.rep("-", level), dash_count, string.rep("-", dash_count)))
      end

      local rest = trim_start(sub(trimmed, dash_count + 1))
      if byte(rest, 1) ~= 62 then fail(k, dash_count + 1, "Expected '>' after dashes") end
      local after_gt = trim_start(sub(rest, 2))
      if after_gt == "" then fail(k, dash_count + 1, "Missing key after '>'") end

      local arrow = find(after_gt, "=>", 1, true)
      if arrow then
        local key = unquote_key(trim(sub(after_gt, 1, arrow - 1)))
        local value_part = trim(sub(after_gt, arrow + 2))
        if key == "" then fail(k, dash_count + 1, "Empty key") end
        local value_col = (arrow - 1) + dash_count + 2

        if byte(value_part, 1) == 91 and net_bracket_depth(value_part) > 0 then
          -- multi-line array: keep reading lines until the brackets balance
          local buf = { value_part }
          local st = { depth = 0, in_quotes = false, escape = false }
          scan(st, value_part)
          local j = k + 1
          while st.depth > 0 do
            if j > hi then
              fail(k, value_col, "Unclosed array: reached end of section before a matching ']'")
            end
            buf[#buf + 1] = "\n"
            buf[#buf + 1] = lines[j]
            scan(st, "\n")
            scan(st, lines[j])
            j = j + 1
          end
          local text = concat(buf)
          local last = #text
          while last > 1 and byte(text, last) ~= 93 do last = last - 1 end
          local inner = sub(text, 2, last - 1)
          insert_key(map, key, parse_array_inner(inner, k, value_col))
          k = j
        else
          insert_key(map, key, parse_value(value_part, k, value_col))
          k = k + 1
        end
      else
        local key = unquote_key(trim(after_gt))
        if key == "" then fail(k, dash_count + 1, "Empty map key") end

        local next_level = level + 1
        local j = k + 1
        while j <= hi do
          local st = trim_start(lines[j])
          if st == "" or byte(st, 1) == 33 then
            j = j + 1
          else
            local _, de = find(st, "^-+")
            if (de or 0) < next_level then break end
            j = j + 1
          end
        end
        insert_key(map, key, parse_map(next_level, lines, k + 1, j - 1))
        k = j
      end
    end
  end
  return map
end

-- ─── documents ──────────────────────────────────────────────────────────────

local function parse_hk(input)
  local lines = U.lines(input)
  local n = #lines
  local config = OMap.new()
  local i = 1

  while i <= n do
    local line = trim_start(lines[i])
    if line == "" or byte(line, 1) == 33 then
      i = i + 1
    elseif byte(line, 1) == 91 then
      local close = find(line, "]", 1, true)
      if not close then fail(i, 1, "Unclosed section header") end
      local name = trim(sub(line, 2, close - 1))
      if name == "" then fail(i, close, "Empty section name") end

      -- the section ends at the next `[`-led line that is not inside an array
      local e, depth = i + 1, 0
      while e <= n do
        local nl = lines[e]
        if depth == 0 and byte(trim_start(nl), 1) == 91 then break end
        depth = depth + net_bracket_depth(nl)
        e = e + 1
      end

      config:set(name, parse_map(1, lines, i + 1, e - 1))
      i = e
    else
      fail(i, 1, "Expected section header")
    end
  end
  return config
end

--- Parses `.hk` text. Returns the document (`OMap` of sections) or `nil, HkError`.
function P.parse_hk(input)
  return E.try(parse_hk, input)
end

-- Rust `io::Error` Display: "No such file or directory (os error 2)".
local function io_message(msg, code)
  msg = tostring(msg):gsub("^.-: ", "", 1)
  if code then return msg .. " (os error " .. code .. ")" end
  return msg
end
P.io_message = io_message

--- Reads a whole file. Returns the text, or `nil, HkError`.
function P.read_file(path)
  local f, msg, code = io.open(path, "rb")
  if not f then return nil, E.io(io_message(msg, code)) end
  local data, rmsg, rcode = f:read("*a")
  f:close()
  if data == nil then return nil, E.io(io_message(rmsg, rcode)) end
  return data
end

--- Loads and parses a file. Like the Rust version it normalises line endings
--- (`\r\n` -> `\n`) and rejects invalid UTF-8 with an I/O error.
function P.load_hk_file(path)
  local data, err = P.read_file(path)
  if data == nil then return nil, err end
  if not U.is_valid_utf8(data) then
    return nil, E.io("stream did not contain valid UTF-8")
  end
  local lines = U.lines(data)
  local buf = {}
  for i = 1, #lines do buf[i] = lines[i] .. "\n" end
  return P.parse_hk(concat(buf))
end

return P
