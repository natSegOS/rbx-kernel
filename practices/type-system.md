# Luau Type System

## Strictness Modes

Every file declares its mode at the top. Omitting the directive defaults to `--!nonstrict`.

| Directive | Behavior |
|-----------|----------|
| `--!nocheck` | Type inference disabled entirely. No warnings. |
| `--!nonstrict` | Unknown types default to `any`. Reduces false positives. |
| `--!strict` | Full inference. Variables typed from assignment. Catches all mismatches. |

Use `--!strict` for all new modules. Reserve `--!nonstrict` only for legacy interop boundaries.

---

## Structural Typing

Luau uses **structural** (shape-based) typing, not nominal. Two tables are compatible if their shapes align — there is no class identity check.

---

## Basic Primitives

The ten built-in types: `nil`, `string`, `number`, `boolean`, `table`, `function`, `thread`, `userdata`, `vector`, `buffer`.

- `table` and `function` use dedicated annotation syntax, not the bare keyword.
- `vector` cannot be referenced by name in annotations.
- `userdata` requires a concrete embedder-provided type.

### Special Types

| Type | Description |
|------|-------------|
| `any` | Opts out of type checking entirely. Avoid — it silences all errors. |
| `unknown` | Top type (union of all types). Safe alternative to `any`; requires explicit refinement before use. |
| `never` | Bottom type. No value inhabits it. Produced by exhausted refinements. |

### Singleton Types

String and boolean literals are valid types:

```lua
type Direction = "left" | "right" | "up" | "down"
type Flag = true | false
```

Number singletons are intentionally **not supported**.

### Nil Inference

The type checker avoids inferring `nil` for uninitialized locals. This allows a variable to be assigned different types later without a conflict.

---

## Function Types

Syntax: `(ParamTypes) -> ReturnType`

```lua
local add: (number, number) -> number
local cb: () -> ()
local fallible: (string) -> (number, string?) -- multiple returns
```

In `--!strict` mode, an unannoted identity function infers as `<A>(A) -> A`.
In `--!nonstrict`, the same function infers as `(any) -> any`.

### Variadic Parameters

```lua
local f: (...number) -> number
```

### Type Packs

Type packs represent ordered lists of types for multi-return and variadic scenarios. Generic type packs (`U...`) can hold zero or more heterogeneous types:

```lua
type Mapper<T..., U...> = ((...T) -> ...U) -> (...T) -> ...U
```

---

## Table Types

### Unsealed Tables (table literals)

Created by a table literal `{}`. New properties can be added and their types accumulate until the table leaves its scope, at which point it **seals automatically**.

Unsealed tables are **exact**: every property must appear in the type. Absent properties are treated as `nil`.

```lua
local t = {}    -- unsealed
t.x = 1        -- type of t becomes { x: number }
t.y = "hello"  -- type becomes { x: number, y: string }
-- t seals when it escapes this scope
```

An explicit type annotation seals the table immediately.

### Sealed Tables (annotated or returned)

Created by explicit annotation or returned from a function. Structure is **immutable** — no new properties can be added.

Sealed tables are **inexact**: the table may carry properties not mentioned in the type. This enables width subtyping — a table with more fields satisfies a type requiring fewer.

```lua
type Point2D = { x: number, y: number }
type Point3D = { x: number, y: number, z: number }

-- Point3D is a subtype of Point2D (width subtyping)
local function printX(p: Point2D)
    print(p.x)
end
local p3: Point3D = { x = 1, y = 2, z = 3 }
printX(p3)  -- OK
```

### Generic Tables

A symbol with no annotation and no inferred type. Indexing it requests a matching table interface dynamically.

### Indexers

Array-like shorthand:

```lua
type StringArray = {string}          -- equivalent to {[number]: string}
type StringMap = {[string]: boolean} -- string-keyed map
```

Mixed indexers are allowed:

```lua
type Hybrid = { [number]: string, n: number }
```

---

## Union Types

A value that can be one of several types. Written with `|`:

```lua
type StringOrNumber = string | number
type MaybeString = string?  -- shorthand for string | nil
```

**Limitation:** You cannot call a value typed as a union of two or more function types directly. Narrow it first.

### Tagged Unions

Discriminated unions via a shared tag property. The type checker narrows automatically:

```lua
type Ok<T> = { type: "ok", value: T }
type Err<E> = { type: "err", error: E }
type Result<T, E> = Ok<T> | Err<E>

local function handle(r: Result<number, string>)
    if r.type == "ok" then
        print(r.value)  -- r is Ok<number> here
    else
        print(r.error)  -- r is Err<string> here
    end
end
```

---

## Intersection Types

A value that satisfies all listed types simultaneously. Written with `&`:

```lua
type Draggable = { drag: (self: Draggable) -> () }
type Resizable = { resize: (self: Resizable, w: number, h: number) -> () }
type Widget = Draggable & Resizable
```

**Limitations:**
- Primitive intersections are impossible: `string & number` is `never`.
- User-defined overloaded functions are not supported (some stdlib functions use them internally).

Primary use: combining table shapes and defining function overloads for type narrowing.

---

## Type Annotations and Casts

Annotate with `:`:

```lua
local x: number = 42
local names: {string} = {}
```

Cast with `::` when inference is too broad or you need to assert a type:

```lua
local raw = getValue() :: string
```

Cast rules:
- One operand must be a subtype of the other, or one must be `any`.
- With multiple return values, `::` preserves only the first value; the rest are discarded.
- Casts are **checked** — incompatible types (neither a subtype of the other) are rejected unless you go through `any`.

---

## Module Resolution and Cyclic Dependencies

`require` paths must be **statically determinable**. Dynamic or computed paths cannot be type-checked.

Cyclic module dependencies confuse the type checker. Break cycles by casting the problematic reference to `any`:

```lua
local OtherModule = require(path) :: any
```

Structure module graphs as acyclic directed graphs. Use the `any` cast only as a last resort.
