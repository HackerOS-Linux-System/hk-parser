rockspec_format = "3.0"
package = "hk-parser"
version = "4.0.0-1"

source = {
   url = "git+https://github.com/HackerOS-Linux-System/hk-parser.git",
   tag = "v4.0.0",
}

description = {
   summary = "Pure-Lua parser for HackerOS .hk config files: parse, query, edit and write (1:1 with the Rust crate)",
   detailed = [[
      Parses HackerOS `.hk` configuration files (sections, typed values, nested
      maps, arrays, `${section.key}` / `${env:VAR}` interpolation), lets you
      query and edit them with dotted paths and writes them back with key order
      preserved. Since 4.0 the library is written in pure Lua - a 1:1 port of
      the Rust reference implementation - so it needs no Rust toolchain, no
      native module and no linking. Lua 5.1 - 5.5 and LuaJIT.
   ]],
   homepage = "https://github.com/HackerOS-Linux-System/hk-parser",
   license = "MIT",
   labels = { "config", "parser", "hackeros" },
}

dependencies = {
   "lua >= 5.1",
}

-- Pure Lua: nothing to compile, so no Lua headers / compiler are needed.
build = {
   type = "none",
   install = {
      lua = {
         ["hk_parser"]           = "luarocks/lua/hk_parser.lua",
         ["hk_parser_core"]      = "luarocks/lua/hk_parser_core.lua",
         ["hk_parser.core"]      = "luarocks/lua/hk_parser/core.lua",
         ["hk_parser.error"]     = "luarocks/lua/hk_parser/error.lua",
         ["hk_parser.omap"]      = "luarocks/lua/hk_parser/omap.lua",
         ["hk_parser.parser"]    = "luarocks/lua/hk_parser/parser.lua",
         ["hk_parser.resolve"]   = "luarocks/lua/hk_parser/resolve.lua",
         ["hk_parser.serialize"] = "luarocks/lua/hk_parser/serialize.lua",
         ["hk_parser.util"]      = "luarocks/lua/hk_parser/util.lua",
         ["hk_parser.value"]     = "luarocks/lua/hk_parser/value.lua",
      },
      bin = {
         ["hk-parser"] = "luarocks/bin/hk-parser.lua",
      },
   },
}

test = {
   type = "command",
   script = "luarocks/test/run.lua",
}
