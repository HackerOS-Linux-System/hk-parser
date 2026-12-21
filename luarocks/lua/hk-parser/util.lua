local byte, sub, find, rep, format = string.byte, string.sub, string.find, string.rep, string.format
local concat = table.concat
local floor, huge = math.floor, math.huge

local U = {}

-- ─── Unicode whitespace (Rust `char::is_whitespace` == Unicode White_Space) ──

-- Byte length of the whitespace character starting at byte `i`, or nil.
local function ws_at(s, i)
  local b = byte(s, i)
  if not b then return nil end
  if b == 32 or (b >= 9 and b <= 13) then return 1 end
  if b == 0xC2 then
    local c = byte(s, i + 1)
    if c == 0x85 or c == 0xA0 then return 2 end
  elseif b == 0xE1 then
    if byte(s, i + 1) == 0x9A and byte(s, i + 2) == 0x80 then return 3 end
  elseif b == 0xE2 then
    local c, d = byte(s, i + 1), byte(s, i + 2)
    if c == 0x80 and d and ((d >= 0x80 and d <= 0x8A) or d == 0xA8 or d == 0xA9 or d == 0xAF) then return 3 end
    if c == 0x81 and d == 0x9F then return 3 end
  elseif b == 0xE3 then
    if byte(s, i + 1) == 0x80 and byte(s, i + 2) == 0x80 then return 3 end
  end
  return nil
end

-- Byte length of the whitespace character ENDING at byte `j`, or nil.
local function ws_before(s, j)
  local b = byte(s, j)
  if not b then return nil end
  if b == 32 or (b >= 9 and b <= 13) then return 1 end
  if j >= 2 and ws_at(s, j - 1) == 2 then return 2 end
  if j >= 3 and ws_at(s, j - 2) == 3 then return 3 end
  return nil
end

function U.trim_start(s)
  local i = 1
  while true do
    local n = ws_at(s, i)
    if not n then break end
    i = i + n
  end
  if i == 1 then return s end
  return sub(s, i)
end

function U.trim_end(s)
  local j = #s
  while j >= 1 do
    local n = ws_before(s, j)
    if not n then break end
    j = j - n
  end
  if j == #s then return s end
  return sub(s, 1, j)
end

function U.trim(s)
  return U.trim_start(U.trim_end(s))
end

function U.starts_with(s, p)
  return sub(s, 1, #p) == p
end

function U.ends_with(s, p)
  return p == "" or sub(s, -#p) == p
end

-- Plain (non-pattern) global replace, left to right, non-overlapping.
function U.replace(s, from, to)
  if from == "" or not find(s, from, 1, true) then return s end
  local out, pos = {}, 1
  while true do
    local a, b = find(s, from, pos, true)
    if not a then break end
    out[#out + 1] = sub(s, pos, a - 1)
    out[#out + 1] = to
    pos = b + 1
  end
  out[#out + 1] = sub(s, pos)
  return concat(out)
end

-- Split on a single-byte separator, keeping empty parts (Rust `str::split`).
function U.split(s, sep)
  local parts, pos = {}, 1
  while true do
    local a = find(s, sep, pos, true)
    if not a then
      parts[#parts + 1] = sub(s, pos)
      return parts
    end
    parts[#parts + 1] = sub(s, pos, a - 1)
    pos = a + #sep
  end
end

-- Rust `str::lines`: split on "\n", drop ONE trailing "\r" of every line that
-- was terminated by "\n"; no empty trailing line.
function U.lines(s)
  local out, n, pos, len = {}, 0, 1, #s
  while pos <= len do
    local nl = find(s, "\n", pos, true)
    if nl then
      local e = nl - 1
      if e >= pos and byte(s, e) == 13 then e = e - 1 end
      n = n + 1
      out[n] = sub(s, pos, e)
      pos = nl + 1
    else
      n = n + 1
      out[n] = sub(s, pos)
      break
    end
  end
  return out
end

-- ─── UTF-8 ──────────────────────────────────────────────────────────────────

-- Length of the valid UTF-8 sequence at `i` (1..4), or nil plus the number of
-- bytes forming the maximal invalid prefix (Rust's `from_utf8_lossy` unit).
local function utf8_at(s, i)
  local b = byte(s, i)
  if b < 0x80 then return 1 end
  local need, lo, hi
  if b >= 0xC2 and b <= 0xDF then need, lo, hi = 1, 0x80, 0xBF
  elseif b == 0xE0 then need, lo, hi = 2, 0xA0, 0xBF
  elseif b == 0xED then need, lo, hi = 2, 0x80, 0x9F
  elseif b >= 0xE1 and b <= 0xEF then need, lo, hi = 2, 0x80, 0xBF
  elseif b == 0xF0 then need, lo, hi = 3, 0x90, 0xBF
  elseif b >= 0xF1 and b <= 0xF3 then need, lo, hi = 3, 0x80, 0xBF
  elseif b == 0xF4 then need, lo, hi = 3, 0x80, 0x8F
  else return nil, 1 end
  local c = byte(s, i + 1)
  if not c or c < lo or c > hi then return nil, 1 end
  for k = 2, need do
    c = byte(s, i + k)
    if not c or c < 0x80 or c > 0xBF then return nil, k end
  end
  return need + 1
end

function U.is_valid_utf8(s)
  if not find(s, "[\128-\255]") then return true end
  local i, n = 1, #s
  while i <= n do
    local len = utf8_at(s, i)
    if not len then return false end
    i = i + len
  end
  return true
end

-- `String::from_utf8_lossy`: every maximal invalid prefix becomes U+FFFD.
function U.lossy(s)
  if not find(s, "[\128-\255]") then return s end
  local out, i, n, from = {}, 1, #s, 1
  while i <= n do
    local len, bad = utf8_at(s, i)
    if len then
      i = i + len
    else
      out[#out + 1] = sub(s, from, i - 1)
      out[#out + 1] = "\239\191\189"
      i = i + bad
      from = i
    end
  end
  if from == 1 then return s end
  out[#out + 1] = sub(s, from)
  return concat(out)
end

-- ─── f64 <-> text ───────────────────────────────────────────────────────────

local function is_mantissa(m)
  if m:match("^%d+$") then return true end
  local a, b = m:match("^(%d*)%.(%d*)$")
  return a ~= nil and (#a > 0 or #b > 0)
end

--- Rust `f64::from_str`: optional sign, then `inf`/`infinity`/`nan` (any case)
--- or `digits[.digits][e[+-]digits]` with at least one mantissa digit.
--- Returns a float or nil.
function U.parse_f64(s)
  local sign, body = s:match("^([+-]?)(.*)$")
  local low = body:lower()
  if low == "inf" or low == "infinity" then
    return sign == "-" and -huge or huge
  end
  if low == "nan" then return 0 / 0 end
  local m, e = body:match("^([%d%.]*)[eE]([+-]?%d+)$")
  if not m then
    m = body
    if m:find("[eE]") then return nil end
  end
  if not is_mantissa(m) then return nil end
  local lit = m
  if not lit:find(".", 1, true) then lit = lit .. ".0" end
  if e then lit = lit .. "e" .. e end
  local v = tonumber(lit)
  if v == nil then return nil end
  v = v + 0.0
  if sign == "-" then v = -v end
  return v
end

-- Decimal-string increment/decrement of a non-negative integer string.
local function dec_inc(d)
  local t, i = {}, #d
  for k = 1, #d do t[k] = byte(d, k) - 48 end
  while i >= 1 do
    if t[i] == 9 then t[i] = 0; i = i - 1 else t[i] = t[i] + 1; break end
  end
  local s = ""
  for k = 1, #d do s = s .. t[k] end
  if i == 0 then s = "1" .. s end
  return s
end

local function dec_dec(d)
  local t, i = {}, #d
  for k = 1, #d do t[k] = byte(d, k) - 48 end
  while i >= 1 do
    if t[i] == 0 then t[i] = 9; i = i - 1 else t[i] = t[i] - 1; break end
  end
  if i == 0 then return nil end
  local s = ""
  for k = 1, #d do s = s .. t[k] end
  s = s:gsub("^0+", "")
  if s == "" then return nil end
  return s
end

--- Shortest decimal digits that round-trip to `x` (x finite, > 0).
--- Returns `digits, pos` such that x == 0.<digits> * 10^pos.
--- Like Rust's float printing, an exact tie between two shortest candidates
--- rounds UP (printf would round half to even).
local function shortest(x)
  for p = 1, 17 do
    local s = format("%." .. (p - 1) .. "e", x)
    local m, ex = s:match("^(%d[%.%d]*)e([+-]%d+)$")
    local D = m:gsub("%.", "")
    local f = tonumber(ex) - (p - 1)
    local cands

    -- exact tie? (the exact expansion ends right after one more digit "5")
    local tie
    local s2 = format("%." .. p .. "e", x)
    if s2:find("5e[+-]%d+$") and tonumber(s2) == x then
      local long = format("%." .. (p + 40) .. "e", x)
      local lm, lex = long:match("^(%d[%.%d]*)e([+-]%d+)$")
      local LD = lm:gsub("%.", "")
      if sub(LD, p + 1, p + 1) == "5" and not find(sub(LD, p + 2), "[1-9]") then
        tie = { sub(LD, 1, p), tonumber(lex) - (p - 1) }
      end
    end
    if tie then
      f = tie[2]
      cands = { dec_inc(tie[1]), tie[1] }
    elseif tonumber(D .. "e" .. f) == x then
      cands = { D }
    else
      cands = { dec_inc(D), dec_dec(D) }
    end
    for _, c in ipairs(cands) do
      if c and tonumber(c .. "e" .. f) == x then
        local pos = f + #c
        c = c:gsub("0+$", "")
        return c, pos
      end
    end
  end
  local s = format("%.16e", x)
  local m, ex = s:match("^(%d[%.%d]*)e([+-]%d+)$")
  local D = m:gsub("%.", "")
  local pos = tonumber(ex) + 1
  D = D:gsub("0+$", "")
  return D, pos
end

--- Rust `f64` Display (`{}` / `to_string()`): shortest round-trip digits,
--- never scientific notation; `2.0` prints as `2`.
function U.f64_display(x)
  if x ~= x then return "NaN" end
  if x == huge then return "inf" end
  if x == -huge then return "-inf" end
  if x == 0 then return (1 / x < 0) and "-0" or "0" end
  local neg = x < 0
  if neg then x = -x end
  if x < 1e15 and x == floor(x) then
    local out = format("%.0f", x)
    return neg and ("-" .. out) or out
  end
  local D, pos = shortest(x)
  local out
  if pos <= 0 then
    out = "0." .. rep("0", -pos) .. D
  elseif pos >= #D then
    out = D .. rep("0", pos - #D)
  else
    out = sub(D, 1, pos) .. "." .. sub(D, pos + 1)
  end
  return neg and ("-" .. out) or out
end

--- Rust `f64` Debug (`{:?}`): like Display but always keeps a fractional part
--- (`1.0`) and switches to `1e16` / `1.5e-7` style outside [1e-4, 1e16).
function U.f64_debug(x)
  if x ~= x then return "NaN" end
  if x == huge then return "inf" end
  if x == -huge then return "-inf" end
  if x == 0 then return (1 / x < 0) and "-0.0" or "0.0" end
  local neg = x < 0
  local ax = neg and -x or x
  local out
  if ax >= 1e16 or ax < 1e-4 then
    local D, pos = shortest(ax)
    local m = sub(D, 1, 1)
    if #D > 1 then m = m .. "." .. sub(D, 2) end
    out = m .. "e" .. (pos - 1)
  else
    out = U.f64_display(ax)
    if not out:find(".", 1, true) then out = out .. ".0" end
  end
  return neg and ("-" .. out) or out
end

--- Rust `str` Debug (`{:?}`): quoted, with the common escapes. Control
--- characters become `\u{..}`; exotic non-printable Unicode is left as is.
function U.str_debug(s)
  local out = s:gsub('[%c\\"\127]', function(c)
    if c == "\\" then return "\\\\"
    elseif c == '"' then return '\\"'
    elseif c == "\n" then return "\\n"
    elseif c == "\r" then return "\\r"
    elseif c == "\t" then return "\\t"
    elseif c == "\0" then return "\\0"
    end
    return format("\\u{%x}", byte(c))
  end)
  out = out:gsub("\194([\128-\159])", function(c) return format("\\u{%x}", byte(c)) end)
  return '"' .. out .. '"'
end

-- Rust `usize::from_str` for a run of ASCII digits: nil on overflow (> 2^64-1).
function U.parse_usize(digits)
  local d = digits:gsub("^0+", "")
  if d == "" then return 0 end
  if #d > 20 or (#d == 20 and d > "18446744073709551615") then return nil end
  return tonumber(d)
end

-- Byte-wise "less than" (independent of the C locale, like Rust `String::cmp`).
function U.bytes_lt(a, b)
  if a == b then return false end
  local la, lb = #a, #b
  local n = la < lb and la or lb
  for i = 1, n do
    local x, y = byte(a, i), byte(b, i)
    if x ~= y then return x < y end
  end
  return la < lb
end

return U
