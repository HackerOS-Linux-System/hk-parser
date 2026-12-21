#!/usr/bin/env lua
-- hk-parser (Lua) — the same command line as the Rust binary:
--   hk-parser -i FILE [-v] [-r] [-o OUT]
--     -i, --input FILE    .hk file to read
--     -v, --validate      only check that the file parses
--     -r, --resolve       expand ${...} interpolations
--     -o, --output FILE   write the (re-serialised) result to FILE instead of stdout
local hk = require("hk_parser")

local function usage(code)
  local out = code == 0 and io.stdout or io.stderr
  out:write("hk-parser " .. hk.VERSION .. " — parse, validate and re-serialise HackerOS .hk files\n\n" ..
    "usage: hk-parser -i FILE [-v] [-r] [-o OUT]\n" ..
    "  -i, --input FILE    .hk file to read\n" ..
    "  -v, --validate      only check that the file parses\n" ..
    "  -r, --resolve       expand ${section.key} / ${env:VAR}\n" ..
    "  -o, --output FILE   write the result to FILE instead of stdout\n" ..
    "  -h, --help          show this help\n" ..
    "  -V, --version       show the version\n")
  os.exit(code)
end

local input, output, validate, resolve
local i = 1
while i <= #arg do
  local a = arg[i]
  if a == "-i" or a == "--input" then i = i + 1; input = arg[i]
  elseif a == "-o" or a == "--output" then i = i + 1; output = arg[i]
  elseif a == "-v" or a == "--validate" then validate = true
  elseif a == "-r" or a == "--resolve" then resolve = true
  elseif a == "-h" or a == "--help" then usage(0)
  elseif a == "-V" or a == "--version" then print("hk-parser " .. hk.VERSION); os.exit(0)
  else io.stderr:write("unknown argument: " .. tostring(a) .. "\n"); usage(2) end
  i = i + 1
end
if not input then usage(2) end

local cfg, msg, info = hk.load(input, { resolve = resolve })
if not cfg then
  io.stderr:write((info and info.rendered) or ("error: " .. tostring(msg) .. "\n"))
  os.exit(1)
end

if validate then
  print("OK: " .. input .. " is valid")
  os.exit(0)
end

if output then
  local ok, werr = cfg:write_file(output)
  if not ok then io.stderr:write("error: " .. tostring(werr) .. "\n"); os.exit(1) end
  print("Wrote " .. output)
else
  print(cfg:serialize())
end
