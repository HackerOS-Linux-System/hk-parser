local E = {}

local HkError = { __name = "hk_parser.HkError" }
E.HkError = HkError
HkError.__tostring = function(e) return e.display end

local function make(fields)
  return setmetatable(fields, HkError)
end

function E.is(x)
  return getmetatable(x) == HkError
end

function E.io(message)
  return make({ variant = "Io", kind = "io", message = message, display = "IO error: " .. message })
end

function E.parse(line, column, message)
  return make({
    variant = "Parse", kind = "parse", line = line, column = column, message = message,
    display = "Parse error at line " .. line .. ", column " .. column .. ": " .. message,
  })
end

function E.type_mismatch(expected, found)
  return make({
    variant = "TypeMismatch", kind = "type", expected = expected, found = found,
    display = "Type mismatch: expected " .. expected .. ", found " .. found,
  })
end

function E.missing_field(name)
  return make({ variant = "MissingField", kind = "missing", name = name, display = "Missing field: " .. name })
end

function E.invalid_reference(ref)
  return make({ variant = "InvalidReference", kind = "reference", name = ref, display = "Invalid reference: " .. ref })
end

function E.cyclic_reference(path)
  return make({ variant = "CyclicReference", kind = "cycle", name = path, display = "Cyclic reference detected: " .. path })
end

function E.key_conflict(key)
  return make({ variant = "KeyConflict", kind = "conflict", name = key, display = "Key conflict: " .. key })
end

--- Run `f(...)`; HkErrors raised inside come back as `nil, err`, anything else
--- (a genuine bug) is re-raised untouched.
function E.try(f, ...)
  local ok, res = pcall(f, ...)
  if ok then return res end
  if getmetatable(res) == HkError then return nil, res end
  error(res, 0)
end

-- ─── rustc-style rendering (plain text — no ANSI colours) ──────────────────

local function hint_for(message)
  local function has(s) return message:find(s, 1, true) ~= nil end
  if has("Expected key or map header") then
    return "every non-blank, non-comment line must start with one or more '-' followed by '>', e.g. \"-> key => value\""
  elseif has("Expected '>' after dashes") then
    return "dashes must be immediately followed by '>', e.g. \"-> key\" not \"- key\" or \"->key \""
  elseif has("Missing key after '>'") or has("Empty key") or has("Empty map key") then
    return "write a key name right after '>', e.g. \"-> name => value\""
  elseif has("Inconsistent nesting level") then
    return "nesting must increase by exactly one dash per level: '->', then '-->', then '--->' — don't skip a level"
  elseif has("Unclosed array") then
    return "every '[' that opens an array needs a matching ']' — check for a missing closing bracket"
  elseif has("Unclosed section header") then
    return "section headers need a closing ']', e.g. \"[metadata]\""
  elseif has("Empty section name") then
    return "put a name between the brackets, e.g. \"[metadata]\" not \"[]\""
  elseif has("Expected section header") then
    return "top-level content must start with a \"[section]\" header before any \"-> key => value\" lines"
  elseif has("Empty value") then
    return "there's nothing after '=>' — remove the key or give it a value"
  end
  return nil
end

local function render_snippet(out, source, line, column)
  if line == 0 then return end
  local lines = require("hk_parser.util").lines(source)
  local err_line = lines[line]
  if err_line == nil then return end
  local width = #tostring(line)

  local function gutter(n, content)
    out[#out + 1] = string.format("  %" .. width .. "s | %s\n", tostring(n), content)
  end

  if line > 1 and lines[line - 1] ~= nil then gutter(line - 1, lines[line - 1]) end
  gutter(line, err_line)
  local caret_offset = column > 0 and (column - 1) or 0
  out[#out + 1] = string.format("  %" .. width .. "s | %s^\n", "", string.rep(" ", caret_offset))
  if lines[line + 1] ~= nil then gutter(line + 1, lines[line + 1]) end
end

--- Multi-line, rustc-style text for `err` (boxed snippet with a `^` caret and
--- a short hint for common mistakes). `source` is the text that was parsed.
function E.render(err, source)
  local out = {}
  local v = err.variant
  if v == "Parse" then
    out[#out + 1] = "error: " .. err.message .. "\n"
    out[#out + 1] = string.format("  --> line %d, column %d\n", err.line, err.column)
    render_snippet(out, source or "", err.line, err.column)
    local hint = hint_for(err.message)
    if hint then out[#out + 1] = "  hint: " .. hint .. "\n" end
  elseif v == "TypeMismatch" then
    out[#out + 1] = "error: type mismatch\n"
    out[#out + 1] = "  expected " .. err.expected .. ", found " .. err.found .. "\n"
  elseif v == "InvalidReference" then
    out[#out + 1] = "error: invalid reference\n"
    out[#out + 1] = "  " .. err.name .. "\n"
    out[#out + 1] = "  hint: the referenced key must exist and be reachable from the top of the file\n"
  elseif v == "CyclicReference" then
    out[#out + 1] = "error: cyclic reference\n"
    out[#out + 1] = "  " .. err.name .. "\n"
    out[#out + 1] = "  hint: this key (transitively) refers back to itself through `${...}` interpolation\n"
  elseif v == "KeyConflict" then
    out[#out + 1] = "error: key conflict\n"
    out[#out + 1] = "  duplicate key '" .. err.name .. "' in the same map\n"
  elseif v == "MissingField" then
    out[#out + 1] = "error: missing field\n"
    out[#out + 1] = "  '" .. err.name .. "' is required but was not found\n"
  else -- Io
    out[#out + 1] = "error: I/O error\n"
    out[#out + 1] = "  " .. err.message .. "\n"
  end
  return table.concat(out)
end

--- `render` to stderr (kept for parity with `HkError::pretty_print`).
function E.pretty_print(err, source)
  io.stderr:write(E.render(err, source))
end

return E
