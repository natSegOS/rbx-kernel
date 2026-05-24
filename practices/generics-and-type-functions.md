# Generics and Type Functions

## Generics

A generic is a type parameter that allows a single function or type alias to operate uniformly over many types while preserving type information. Prefer generics over `any` whenever you need a "passthrough" type relationship.

### Generic Functions

The type checker infers generics automatically for identity-like functions. Explicit annotation:

```lua
local function identity<T>(value: T): T
    return value
end

local function reverse<T>(arr: {T}): {T}
    -- ...
end
```

Built-in generics follow the same rules:
```lua
-- table.insert signature:
-- <T>({T}, T) -> ()
```

### Generic Type Aliases

```lua
type Option<T> = { some: true, value: T } | { some: false }
type Map<K, V> = { [K]: V }
```

### Explicit Type Instantiation

Provide type arguments explicitly using `<Type>` at the call site when inference is ambiguous or you need to constrain to a supertype:

```lua
local result = identity<string>("hello")
local multi = func<string, number>("a", 1)
```

**Limitation:** Generic functions cannot have **default values** for type parameters.

---

## Type Packs

Type packs represent ordered lists of types, used for multi-return functions and variadic parameters.

### Variadic Type Packs (`...T`)

All elements are the same type `T`:

```lua
local function sum(...: number): number
```

### Generic Type Packs (`U...`)

Zero or more elements, each potentially a different type. More expressive than variadic packs:

```lua
type Mapper<T..., U...> = ((...T) -> ...U) -> (...T) -> ...U
```

Multiple type pack parameters are supported in a single definition.

---

## Type Functions

Type functions run **at analysis time** and operate on types instead of runtime values. They produce types as output.

```lua
-- keyof<T> is a built-in type function
-- accepts a table type, returns union of its property-name singletons
type Keys = keyof<{ x: number, y: string }>
-- Keys = "x" | "y"
```

### Writing Type Functions

Type functions have access to a curated global environment at analysis time:

| Category | Available |
|----------|-----------|
| Control | `assert`, `error`, `print` |
| Introspection | `type`, `typeof`, `getmetatable`, `setmetatable` |
| Tables | `next`, `ipairs`, `pairs`, `rawget`, `rawset`, `rawlen`, `raweq` |
| Packing | `select`, `unpack` |
| Conversion | `tonumber`, `tostring` |
| Libraries | `math`, `string`, `bit32`, `utf8`, `buffer`, `table` |
| Types API | `types` library (primary tool for type manipulation) |

Type functions can:
- Transform existing types using the `types` library
- Create new types dynamically
- Return union types of singleton/literal types
- Iterate over table properties

### Recursive Type Aliases (RFC: Relax Recursive Type Restriction)

**Current limitation:** Indirect recursion in parameterized type aliases is blocked. Direct recursion works:

```lua
type Tree<T> = { data: T, children: {Tree<T>} }  -- OK
```

But parameterized indirect recursion fails — for example, `Promise<T>` cannot define `andThen` with a callback returning `Promise<U>` in the current type checker.

**Workaround:** Split the recursive reference through a separate alias or cast through `any`:

```lua
type PromiseImpl<T> = {
    andThen: (self: PromiseImpl<T>, cb: (T) -> any) -> any
}
type Promise<T> = PromiseImpl<T>
```

**RFC status:** The "relax-recursive-type-restriction" RFC proposes isorecursive types treating aliases as lazy-expanding type functions. When implemented, this will allow the full pattern. Track progress at `rfcs.luau.org`.
