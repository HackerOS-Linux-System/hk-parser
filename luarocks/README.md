# hk-parser — Lua library (LuaRocks)

Parse, query, edit and write HackerOS `.hk` configuration files from Lua.

**Since 4.0 this is pure Lua.** The parser, the `${...}` resolver and the serializer
are a line-by-line port of the Rust crate (`../src/*.rs`), so there is **no native
module, no Rust toolchain and no linking** — copy `lua/` anywhere on `package.path`
and it works. Behaviour is 1:1 with the Rust implementation (and therefore with the
H# `bit.io` binding): same grammar, same error messages and line/column numbers,
same output formatting. That is verified by differential tests against the Rust
crate — see [`../tests/parity`](../tests/parity/README.md).

Works on Lua 5.1, 5.2, 5.3, 5.4 and LuaJIT (CI-tested); 5.5 should work, it only
uses core string/table functions.

## Layout

```
luarocks/
├── hk-parser-scm-1.rockspec      dev rockspec (git main)
├── hk-parser-4.0.0-1.rockspec    release rockspec (needs a v4.0.0 git tag)
├── lua/
│   ├── hk_parser.lua             the API you `require "hk_parser"`
│   ├── hk_parser_core.lua        compatibility shim (was the native module before 4.0)
│   └── hk_parser/                1:1 port of the Rust crate
│       ├── core.lua              port of the former src/lua.rs binding — Config object, Lua <-> .hk conversion
│       ├── parser.lua            src/parser.rs
│       ├── resolve.lua           src/resolve.rs — `${...}`, dotted paths, set/delete
│       ├── serialize.lua         src/serialize.rs
│       ├── error.lua             src/error.rs  — HkError, rustc-style rendering
│       ├── value.lua             src/value.rs
│       ├── omap.lua              insertion-ordered map (Rust `IndexMap`)
│       └── util.lua              Rust std behaviour: Unicode trim, `lines`, lossy UTF-8, f64 Display
├── bin/hk-parser.lua             command line tool (same flags as the Rust binary)
├── test/run.lua                  self-contained test-suite (56 tests, no busted)
└── examples/basic.lua
```

## Install

```sh
luarocks install hk-parser                                   # from luarocks.org
# from a checkout (repo root):
luarocks --local make luarocks/hk-parser-scm-1.rockspec
luarocks --local test luarocks/hk-parser-scm-1.rockspec      # optional
```

(Some distro builds of `luarocks` insist on the Lua *headers* being installed even for
pure-Lua rocks — e.g. `liblua5.4-dev` on Debian/Ubuntu.)

Without LuaRocks just run it from the checkout:

```sh
LUA_PATH='luarocks/lua/?.lua' lua5.4 luarocks/test/run.lua   # tests
hl build.hl -- lua luajit                                     # same via build.hl (lua51 lua53 lua54 luajit …)
lua luarocks/bin/hk-parser.lua -i examples/config.hk -r       # CLI
```

## Usage

```lua
local hk = require("hk_parser")

local cfg, err, info = hk.load("config.hk", { resolve = true })
if not cfg then
  io.stderr:write(info.rendered or err, "\n")
  os.exit(1)
end

cfg:get_string("global.name")              --> "Hacker Lang Parser Demo"
cfg:get_number("global.database.port", 5432)
cfg:get("global.tags[0]")                  --> first array element (0-based!)
for key, value in cfg:each("global.database") do ... end   -- file order

cfg:set("global.version", 3):delete("global.production")
assert(cfg:write_file("config.hk"))
```

## API

**Module `hk_parser`**

| function | returns |
|---|---|
| `parse(text [, opts])` / `parse_file(path [, opts])` (= `load`) | `Config` or `nil, err, info` |
| `new()` | empty `Config` |
| `from_table(tbl)` | `Config` or `nil, err, info` |
| `decode(text [, opts])` / `decode_file(path [, opts])` | plain table or `nil, err, info` |
| `encode(tbl)` | `.hk` text or `nil, err, info` |
| `encode_file(tbl, path)` | `true` or `nil, err, info` |
| `is_config(x)`, `VERSION`, `core` (raw core layer, `require "hk_parser.core"`) | |

`opts = { resolve = true }` expands `${section.key}` / `${env:NAME}` immediately.

**`Config` methods**

| method | notes |
|---|---|
| `get(path [, default])` | any value; maps/arrays become plain tables |
| `get_string / get_number / get_bool (path [, default])` | `default` (or `nil`) when absent; **raises** if present with another type. `get_string` renders numbers/booleans as text |
| `expect(path)` | like `get`, raises `missing field: …` when absent |
| `has(path)`, `type_of(path)` | `type_of` → `"string" "number" "bool" "array" "map"` or `nil` |
| `keys([path])`, `sections()`, `len([path])` | file order; no path = sections |
| `each([path])` | iterator: `key, value` for maps (file order), `index, value` for arrays |
| `to_table()` | whole document as plain tables (map order is lost) |
| `set(path, value)` | creates sections/maps as needed, keeps position of existing keys, `nil` deletes; chainable; raises if impossible |
| `delete(path)` | `true` if something was removed |
| `resolve()` | expand interpolations in place → `self` or `nil, err, info` |
| `clone()`, `serialize()` (= `tostring(cfg)`), `write_file(path)` | |

### Paths

`"section.key"`, `"section.list[2]"` — array indices are **0-based**, exactly
as in the `.hk` format (`${arrays.numbers[0]}`); the Lua tables you get back
are ordinary 1-based. For keys that contain `.` or brackets (e.g. the
`.hl-download` key of the libraries format) pass a list: `{"libs", ".hl-download"}`.
Note the parser itself expands dotted keys in a *file* (`-> a.b => 1` becomes
`a` → `b`).

### Errors

* Data problems (syntax errors, unreadable files, cyclic or invalid `${…}`)
  return `nil, message, info` — use `assert(...)` to raise instead.
  `info = { kind, message [, line, column, detail, rendered] }`, `kind` is one
  of `parse io type missing reference cycle conflict`; for `parse` errors
  `rendered` is a rustc-style snippet with a caret (no ANSI colours).
* Programmer mistakes (wrong argument types, typed getter on a value of
  another type, impossible `set`) raise ordinary string errors positioned at
  your call site.

### Types and ordering

* `.hk` numbers are `f64`; integral values arrive as Lua integers on 5.3+
  (`port => 8080` → `8080`, not `8080.0`).
* Lua → `.hk`: a table with keys `1..n` is an array, anything else is a map
  whose keys are written **alphabetically** (Lua tables are unordered); an
  empty table is an empty array. Build with `new()` + `set()` when order
  matters. NaN/inf, functions and cyclic tables are rejected.
* `#cfg` and `pairs(cfg)` (sections) need Lua ≥ 5.2 / LuaJIT 5.2-compat; use
  `cfg:len()` / `cfg:each()` everywhere.

## Publishing to luarocks.org

1. tag the release (`git tag v4.0.0 && git push --tags`), keep the version in
   `Cargo.toml`, `Bit.hk`, `luarocks/lua/hk_parser/core.lua` and
   `hk-parser-<ver>-1.rockspec` in sync;
2. `luarocks upload luarocks/hk-parser-4.0.0-1.rockspec --api-key=…`.
