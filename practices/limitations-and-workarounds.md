# Luau Limitations and Workarounds

A consolidated reference of known type system limitations and the idiomatic workarounds for each.

---

## Recursive Generic Types in Type Aliases

**Limitation:** Indirect recursion in parameterized type aliases is blocked by the current type checker. Direct recursion works but parameterized indirect recursion (e.g., a `Promise<T>` whose `andThen` returns `Promise<U>`) fails.

**Root cause:** The older type inference engine used greedy inference with free types that would attempt to instantiate before the alias resolved. This restriction has not yet been lifted in the production checker.

**Workaround:** Split the recursive reference through a second alias and cast through `any` at the boundary:

```lua
type PromiseImpl<T> = {
    andThen: <U>(self: PromiseImpl<T>, cb: (T) -> U) -> any,
    -- cast return to any; re-annotate at call sites
}
type Promise<T> = PromiseImpl<T>
```

**RFC:** `relax-recursive-type-restriction` proposes isorecursive types. When implemented, aliases will expand lazily like type functions, removing this restriction entirely. Track at `rfcs.luau.org`.

---

## `self` Typing Across OOP Methods

**Limitation:** Luau cannot infer a shared `self` type across multiple methods because methods can be called with alternative invocation patterns (`obj.method(another_obj, ...)`). Constructor inference is also overly permissive without annotations.

**Workaround:** Annotate `self` explicitly on every method:

```lua
function MyClass.someMethod(self: MyClass, arg: string)
    ...
end
```

**Future:** Luau plans to restrict `:` syntax methods to share their self types automatically. Until then, explicit annotation is required.

---

## Union of Function Types

**Limitation:** A value typed as `((A) -> B) | ((C) -> D)` cannot be called directly — the type checker cannot resolve which overload applies.

**Workaround:** Narrow first with a type guard, or redesign as a single function with union parameters and conditional logic:

```lua
type Handler = (string) -> () | (number) -> ()

-- Bad: cannot call h() directly
local h: Handler = ...

-- Good: narrow before calling
if type(h) == "function" then
    -- still limited; restructure the type instead
end
```

Better design: use a single function with union parameter:
```lua
type Handler = (string | number) -> ()
```

---

## Primitive Intersections

**Limitation:** `string & number` is `never` — no value can satisfy both. The type checker rejects these.

**Workaround:** There is no workaround; this is mathematically correct. If you find yourself wanting a primitive intersection, revisit the design — likely you want a union or a tagged table type instead.

---

## Dynamic `require` Paths

**Limitation:** `require` with computed or conditional paths cannot be type-checked. Only statically determinable paths are resolved.

**Workaround:** Always use literal string or module script paths. If you must require conditionally, annotate the result type explicitly:

```lua
local mod = require(dynamicPath) :: ModuleType
```

This sacrifices type checking on the require itself but preserves downstream usage.

---

## Cyclic Module Dependencies

**Limitation:** Circular `require` chains confuse the type checker; it cannot resolve the types of circularly-dependent modules.

**Workaround:** Cast the circular reference to `any`:

```lua
-- In moduleA, which circularly depends on moduleB:
local ModuleB = require(path.to.moduleB) :: any
```

Reserve this for truly unavoidable cycles. Prefer restructuring dependencies as a DAG: extract shared types into a third module that neither depends on the other.

---

## Nil Inference for Uninitialized Locals

**Behavior (not a limitation):** Luau intentionally avoids inferring `nil` for uninitialized locals. This means a local can be assigned a different type later without a conflict. Be aware that this can mask genuine missing-initialization bugs in `--!nonstrict` mode.

**Recommendation:** Use `--!strict` and annotate uninitialized locals explicitly:

```lua
local result: string? = nil  -- explicit intent
```

---

## Multiple Returns and Type Casts

**Limitation:** Applying `::` to a multi-return call discards all values after the first:

```lua
local a, b = f() :: string  -- b is nil; only first return is typed
```

**Workaround:** Destructure first, then cast each variable individually:

```lua
local a, b = f()
local typedA = a :: string
```

---

## Number Singleton Types

**Limitation:** Number literals are not supported as singleton types. Only `string` and `boolean` literals are valid singleton types.

**Workaround:** For a fixed set of numeric codes, use a union of number (losing narrowing) or an enum-style string/tagged table:

```lua
-- Cannot do: type StatusCode = 200 | 404 | 500
-- Do instead:
type StatusCode = "200" | "404" | "500"
-- Or:
type StatusCode = { code: number, label: string }
```

---

## User-Defined Overloaded Functions

**Limitation:** The intersection type `((A) -> B) & ((C) -> D)` models overloads for built-in stdlib functions, but user code cannot define functions with multiple overloaded signatures that the type checker resolves correctly.

**Workaround:** Use union parameter types and runtime narrowing:

```lua
local function process(x: string | number): string
    if type(x) == "string" then
        return x:upper()
    else
        return tostring(x)
    end
end
```

---

## Type Checker and `table.freeze`

**Limitation:** `table.freeze` makes a table read-only at runtime, but the Luau type checker does not currently enforce frozen-table immutability statically (writes to a frozen table are a runtime error, not a type error).

**Workaround:** Document frozen tables clearly; use `read`-only property modifiers in the type annotation to signal intent to the checker:

```lua
type FrozenConfig = { read host: string, read port: number }
```

---

## `vector` Type Name

**Limitation:** The `vector` primitive type cannot be referenced by name in type annotations.

**Workaround:** Use `typeof(vector.create(0, 0, 0))` to obtain the vector type in annotations, or rely on inference.

---

## RFCs in Progress (as of 2025)

These limitations have accepted or pending RFCs and may be resolved in future Luau versions:

| Limitation | RFC |
|-----------|-----|
| Recursive generic type aliases | `relax-recursive-type-restriction` |
| 64-bit integers | `64-bit-integer-type` RFC |
| Abstract module paths | `abstract-module-paths` RFC |
| User-defined type functions (shipped) | `user-defined-type-functions` |
| String interpolation (shipped) | `string-interpolation` |
| `never` and `unknown` types (shipped) | `never-and-unknown-types` |
| Byte buffer type (shipped) | `byte-buffer-type` |
| `math.lerp` (shipped) | `math-lerp` |
| `table.clone` (shipped) | `table-clone` |
