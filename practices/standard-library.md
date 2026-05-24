# Luau Standard Library Reference

Luau's standard library manipulates built-in data types only. It does not interact with a host environment — embedding applications (e.g., Roblox) provide additional APIs separately.

---

## Globals

| Function | Signature | Notes |
|----------|-----------|-------|
| `assert` | `(v: any, msg?: string) -> any` | Raises if falsy. Also acts as a type refinement. |
| `error` | `(msg: any, level?: number) -> never` | Raises an error. |
| `pcall` | `<T...>(f: (...any) -> T..., ...any) -> (boolean, T... \| string)` | Safe call; returns `true, results` or `false, error`. |
| `xpcall` | `<T...>(f: () -> T..., handler: (string) -> any) -> (boolean, T... \| any)` | Like `pcall` with a custom error handler. |
| `type` | `(v: any) -> string` | Returns one of: `"nil"`, `"boolean"`, `"number"`, `"string"`, `"table"`, `"function"`, `"thread"`, `"userdata"`, `"buffer"`, `"vector"`. |
| `typeof` | `(v: any) -> string` | Like `type` but returns Roblox class names for userdata (e.g., `"Part"`). |
| `tostring` | `(v: any) -> string` | String conversion. Calls `__tostring` metamethod if present. |
| `tonumber` | `(v: any, base?: number) -> number?` | Numeric conversion. Returns `nil` on failure. |
| `pairs` | `<K, V>(t: {[K]: V}) -> (() -> (K?, V?))` | Iterates all key-value pairs. |
| `ipairs` | `<V>(t: {V}) -> (() -> (number?, V?))` | Iterates integer-indexed entries in order. |
| `next` | `<K, V>(t: {[K]: V}, k?: K) -> (K?, V?)` | Raw next key-value pair. |
| `select` | `(index: number \| "#", ...) -> ...` | Returns args from `index` onward; `"#"` returns count. |
| `unpack` | `<T>(t: {T}, i?: number, j?: number) -> ...T` | Expands an array into multiple return values. |
| `rawget` | `<K, V>(t: {[K]: V}, k: K) -> V?` | Index without `__index`. |
| `rawset` | `<K, V>(t: {[K]: V}, k: K, v: V) -> {[K]: V}` | Set without `__newindex`. |
| `rawequal` | `(a: any, b: any) -> boolean` | Equality without `__eq`. |
| `rawlen` | `(v: table \| string) -> number` | Length without `__len`. |
| `getmetatable` | `(t: any) -> any` | Returns metatable or `nil`. |
| `setmetatable` | `<T>(t: T, mt: any) -> T` | Sets metatable; returns `t`. |
| `print` | `(...any) -> ()` | Outputs tab-separated values. |
| `gcinfo` | `() -> number` | Returns heap usage in KB. |

---

## `math`

All angles in radians.

| Function | Notes |
|----------|-------|
| `math.abs(x)` | Absolute value |
| `math.ceil(x)` | Round up |
| `math.floor(x)` | Round down |
| `math.round(x)` | Round to nearest (ties to even) |
| `math.sqrt(x)` | Square root |
| `math.pow(x, y)` | Exponentiation (prefer `^` operator) |
| `math.exp(x)` | e^x |
| `math.log(x, base?)` | Natural log or log base |
| `math.max(...)` | Maximum of args |
| `math.min(...)` | Minimum of args |
| `math.fmod(x, y)` | Remainder with sign of `x` |
| `math.modf(x)` | Returns `(integer_part, fractional_part)` |
| `math.ldexp(x, e)` | x * 2^e |
| `math.frexp(x)` | Returns `(mantissa, exponent)` |
| `math.sin/cos/tan(x)` | Trig functions |
| `math.asin/acos(x)` | Inverse trig |
| `math.atan(y, x?)` | Two-argument atan (replaces atan2) |
| `math.sinh/cosh/tanh(x)` | Hyperbolic functions |
| `math.deg(x)` / `math.rad(x)` | Convert between degrees and radians |
| `math.random(m?, n?)` | Random number; `math.randomseed(seed)` to seed |
| `math.noise(x, y?, z?)` | 3D Perlin noise, returns `[-1, 1]` |
| `math.clamp(x, min, max)` | Clamp value to range |
| `math.sign(x)` | Returns `-1`, `0`, or `1` |
| `math.lerp(a, b, t)` | Linear interpolation |
| `math.map(x, a, b, c, d)` | Remap x from [a,b] to [c,d] |
| `math.pi` | π constant |
| `math.huge` | `inf` |

---

## `table`

| Function | Notes |
|----------|-------|
| `table.insert(t, v)` | Append `v` to end |
| `table.insert(t, i, v)` | Insert `v` at position `i` |
| `table.remove(t, i?)` | Remove at `i` (default: last); returns removed value |
| `table.concat(t, sep?, i?, j?)` | Join strings; returns string |
| `table.sort(t, comp?)` | In-place sort; `comp(a, b) -> bool` |
| `table.find(t, v, init?)` | Returns first index of `v`, or `nil` |
| `table.move(a1, f, e, t, a2?)` | Copy `a1[f..e]` into `a2[t..]` |
| `table.create(n, v?)` | Pre-allocate array of length `n` with value `v` |
| `table.clone(t)` | Shallow copy |
| `table.freeze(t)` | Make table read-only (deep freeze requires recursion) |
| `table.pack(...)` | Returns `{n=count, ...args}` |
| `table.unpack(t, i?, j?)` | Expand table; equivalent to `unpack` |
| `table.clear(t)` | Remove all entries |
| `table.getn` / `table.foreach` / `table.foreachi` | **Deprecated** — use `#t`, `pairs`, `ipairs` |

---

## `string`

| Function | Notes |
|----------|-------|
| `string.len(s)` / `#s` | Byte length |
| `string.byte(s, i?, j?)` | Byte values at positions |
| `string.char(...)` | Build string from byte values |
| `string.sub(s, i, j?)` | Substring |
| `string.rep(s, n, sep?)` | Repeat with optional separator |
| `string.reverse(s)` | Reverse bytes |
| `string.upper(s)` / `string.lower(s)` | Case conversion |
| `string.format(fmt, ...)` | `printf`-style formatting |
| `string.find(s, pat, init?, plain?)` | Returns `(start, end, captures...)` or `nil` |
| `string.match(s, pat, init?)` | Returns captures or `nil` |
| `string.gmatch(s, pat)` | Iterator over all matches |
| `string.gsub(s, pat, repl, n?)` | Replace; returns `(result, count)` |
| `string.split(s, sep)` | Split by separator; returns `{string}` |
| `string.pack(fmt, ...)` | Binary pack (fixed platform sizes) |
| `string.unpack(fmt, s, pos?)` | Binary unpack |
| `string.packsize(fmt)` | Size in bytes of packed format |

String methods are also callable as methods on string values: `s:upper()`, `s:find(pat)`, etc.

---

## `coroutine`

| Function | Notes |
|----------|-------|
| `coroutine.create(f)` | Create coroutine (not started) |
| `coroutine.wrap(f)` | Create coroutine; returns callable that resumes |
| `coroutine.resume(co, ...)` | Resume; returns `(true, ...)` or `(false, err)` |
| `coroutine.yield(...)` | Suspend; returns values passed to next `resume` |
| `coroutine.status(co)` | `"running"`, `"suspended"`, `"normal"`, `"dead"` |
| `coroutine.running()` | Returns current coroutine and `isMain` flag |
| `coroutine.isyieldable()` | `true` if current coroutine can yield |
| `coroutine.close(co)` | Close a suspended coroutine |

---

## `bit32`

Operates on 32-bit unsigned integers `[0, 4294967295]`. Inputs are truncated to 32 bits.

| Function | Notes |
|----------|-------|
| `bit32.band(...)` | Bitwise AND |
| `bit32.bor(...)` | Bitwise OR |
| `bit32.bxor(...)` | Bitwise XOR |
| `bit32.bnot(x)` | Bitwise NOT |
| `bit32.btest(...)` | `true` if bitwise AND is non-zero |
| `bit32.lshift(x, n)` | Logical left shift |
| `bit32.rshift(x, n)` | Logical right shift (zero-fill) |
| `bit32.arshift(x, n)` | Arithmetic right shift (sign-extend) |
| `bit32.lrotate(x, n)` | Left rotate |
| `bit32.rrotate(x, n)` | Right rotate |
| `bit32.extract(x, f, w?)` | Extract `w` bits starting at `f` |
| `bit32.replace(x, v, f, w?)` | Replace bits at field |
| `bit32.countlz(x)` | Count leading zeros |
| `bit32.countrz(x)` | Count trailing zeros |
| `bit32.byteswap(x)` | Reverse byte order |

---

## `buffer`

Fixed-size binary memory blocks.

```lua
local b = buffer.create(16)      -- 16-byte buffer, zero-initialized
local b2 = buffer.fromstring("hello")
local s = buffer.tostring(b2)
local n = buffer.len(b)          -- 16
```

| Function | Notes |
|----------|-------|
| `buffer.create(size)` | Allocate `size` bytes |
| `buffer.fromstring(s)` | Wrap string bytes |
| `buffer.tostring(b)` | Convert to string |
| `buffer.len(b)` | Byte length |
| `buffer.copy(dst, doff, src, soff?, len?)` | Copy bytes |
| `buffer.fill(b, off, val, len?)` | Fill with byte value |
| `buffer.readi8/u8/i16/u16/i32/u32(b, off)` | Read integer |
| `buffer.writei8/u8/i16/u16/i32/u32(b, off, v)` | Write integer |
| `buffer.readf32/f64(b, off)` | Read float |
| `buffer.writef32/f64(b, off, v)` | Write float |
| `buffer.readstring(b, off, len)` | Read bytes as string |
| `buffer.writestring(b, off, s, len?)` | Write string bytes |
| `buffer.readbits(b, off, count)` | Read bit field |
| `buffer.writebits(b, off, count, v)` | Write bit field |

---

## `utf8`

| Function | Notes |
|----------|-------|
| `utf8.char(...)` | Codepoints to UTF-8 string |
| `utf8.codepoint(s, i?, j?)` | Returns codepoints |
| `utf8.codes(s)` | Iterator: `(bytepos, codepoint)` |
| `utf8.len(s, i?, j?)` | Character count (not byte count) |
| `utf8.offset(s, n, i?)` | Byte offset of n-th character |
| `utf8.charpattern` | Pattern matching one UTF-8 char |

---

## `os`

| Function | Notes |
|----------|-------|
| `os.clock()` | High-precision CPU time (seconds) |
| `os.time(t?)` | Unix timestamp; optional table `{year, month, day, ...}` |
| `os.date(fmt?, t?)` | Formatted date string or table |
| `os.difftime(t2, t1)` | Difference in seconds |

---

## `debug`

| Function | Notes |
|----------|-------|
| `debug.info(co_or_level, what)` | Returns source, line, name, func object, or arg counts. `what` string: `"s"` source, `"l"` line, `"n"` name, `"f"` function, `"a"` arg counts. |
| `debug.traceback(co?, msg?, level?)` | Human-readable stack traceback string |

---

## `vector` (Roblox / LUA_VECTOR_SIZE)

Configurable via `LUA_VECTOR_SIZE` (3 or 4 components).

| Function / Property | Notes |
|--------------------|-------|
| `vector.create(x, y, z, w?)` | Construct vector |
| `vector.zero` / `vector.one` | Constants |
| `vector.magnitude(v)` | Length |
| `vector.normalize(v)` | Unit vector |
| `vector.dot(a, b)` | Dot product |
| `vector.cross(a, b)` | Cross product (3D) |
| `vector.angle(a, b, axis?)` | Angle between vectors |
| `vector.floor/ceil/abs/sign(v)` | Component-wise ops |
| `vector.clamp(v, min, max)` | Component-wise clamp |
| `vector.max/min(...)` | Component-wise max/min across multiple vectors |
