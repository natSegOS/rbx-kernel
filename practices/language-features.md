# Luau Language Features

## Type Modes (File Directives)

Place at the very first line of the file:

```lua
--!strict
--!nonstrict
--!nocheck
```

See `type-system.md` for behavioral differences.

---

## Compound Assignment

Luau supports in-place mutation operators:

```lua
x += 1
x -= 1
x *= 2
x /= 2
x //= 2   -- floor division
x %= 2
x ^= 2
x ..= " appended"
```

These desugar to `x = x op value`. They are not expressions — they cannot be used inside a larger expression.

---

## String Interpolation

Backtick strings with `{}` expressions:

```lua
local name = "world"
local msg = `Hello, {name}!`
local expr = `Result: {1 + 2 * 3}`
```

Expressions inside `{}` are arbitrary Luau expressions. Nested interpolation is not supported. The result is always a `string`.

---

## If-Else Expressions

Inline conditional values (ternary equivalent):

```lua
local abs = if x >= 0 then x else -x
local label = if score > 90 then "A" elseif score > 80 then "B" else "C"
```

Both branches must be present. The type is the union of both branch types.

---

## Type Declarations

Declare named types at module scope:

```lua
type Point = { x: number, y: number }
type Callback<T> = (value: T) -> ()
```

Export from a module with `export type`:

```lua
export type Result<T, E> = { ok: true, value: T } | { ok: false, err: E }
```

Only `export type` declarations are visible to importers. Value exports use `return`.

---

## Read/Write Access Modifiers on Table Properties

Table type fields support `read` and `write` modifiers for property-level access control:

```lua
type ReadOnly = { read x: number }     -- can read x, cannot write
type WriteOnly = { write x: number }   -- can write x, cannot read (rare)
```

---

## Generic Type Parameters

Functions and type aliases accept type parameters:

```lua
local function wrap<T>(v: T): { value: T }
    return { value = v }
end

type Box<T> = { value: T, tag: string }
```

Explicit call-site instantiation:

```lua
local b = wrap<string>("hello")
```

**Note:** Generic call-site syntax (`func<Type>(args)`) is **only valid when the function is generic and the angle brackets are unambiguous**. Using `<` / `>` in non-generic positions is still a comparison. See `generics-and-type-functions.md` for type pack generics.

---

## Attributes

Attributes modify compiler or analysis behavior on function declarations. They are **not user-definable**.

### `@native`

Enables native code generation for the annotated function. Does **not** cascade to inner functions — each must be annotated separately.

```lua
@native
local function hotPath(n: number): number
    local sum = 0
    for i = 1, n do sum += i end
    return sum
end
```

Equivalent to the file-level `--!native` directive but scoped to one function. Use on compute-intensive pure functions.

### `@deprecated`

Marks a function as deprecated. Triggers linter warnings and distinct LSP styling.

```lua
@deprecated
local function oldApi() end

@deprecated("use newApi() instead")
local function oldApi2() end

@deprecated { use = "newApi", reason = "Removed in v2" }
local function oldApi3() end
```

Variant | Warning message
--------|----------------
Bare `@deprecated` | `Function 'oldApi' is deprecated.`
`use = "newApi"` | `Function 'oldApi' is deprecated, use 'newApi()' instead.`
`reason = "..."` | Appends the reason text.
Both `use` and `reason` | Combines both messages.

For table/class members the message prefix changes to `Member 'Class.method'`.

### Syntax Variants

All equivalent:

```lua
@native
@[native]
@[native()]
```

Multiple attributes in one bracket: `@[native, deprecated]`.

Attribute parameters accept literals only: `nil`, booleans, numbers, strings, and table constructors. No variables or expressions.

---

## For Loops

**Numeric for:**
```lua
for i = start, stop, step? do ... end
```

**Generic for:**
```lua
for k, v in pairs(t) do ... end
for i, v in ipairs(t) do ... end
for k, v in next, t do ... end  -- lower-level, same as pairs
```

---

## Multiple Assignment and Multiple Returns

```lua
local a, b = f()           -- receive multiple returns
local x, y, z = 1, 2, 3   -- multi-assign literals
a, b = b, a                -- swap
```

When a multi-return call is not the last expression, only its first value is used:
```lua
local first, _ = f(), g()  -- f() provides first; g() provides second
```

---

## Metatables

Key metamethods used in this codebase:

| Metamethod | Triggered by |
|-----------|-------------|
| `__index` | `t[k]` when `k` absent |
| `__newindex` | `t[k] = v` when `k` absent |
| `__call` | `t(...)` |
| `__tostring` | `tostring(t)` |
| `__len` | `#t` |
| `__eq`, `__lt`, `__le` | `==`, `<`, `<=` |
| `__add`, `__sub`, `__mul`, `__div`, `__mod`, `__pow`, `__unm` | Arithmetic |
| `__concat` | `..` |

---

## Grammar Highlights

- **Comments:** `--` single-line, `--[[ ]]` multi-line (nestable with level `--[=[...]=]`).
- **Semicolons:** Optional statement separator; rarely needed.
- **Require:** `require(path)` — path must be statically determinable for type checking.
- **Type cast operator:** `::` — e.g., `expr :: TypeName`.
- **Varargs:** `...` inside a vararg function; `select("#", ...)` for count.
