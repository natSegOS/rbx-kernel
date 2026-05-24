# Type Refinements and OOP Patterns

## Type Refinements

Type refinements narrow a variable's type within a conditional branch. The type checker tracks refinements across all lvalues: locals, globals, and property accesses.

### Truthy Check

Narrows away `nil` and `false`:

```lua
local function greet(name: string?)
    if name then
        print(name)  -- name: string here
    end
end
```

### Type Guard

Uses `type()` to narrow to primitives:

```lua
local function process(x: string | number)
    if type(x) == "string" then
        print(x:upper())  -- x: string
    else
        print(x + 1)      -- x: number
    end
end
```

### Equality Check (Singleton Narrowing)

Narrows to a singleton literal type:

```lua
type Color = "red" | "green" | "blue"

local function describe(c: Color)
    if c == "red" then
        -- c: "red" here
    end
end
```

### Composition

Refinements compose with `and`, `or`, `not`. Negation (`not x` or `~=`) flips the refinement:

```lua
local function handle(x: string?)
    if not x then
        return  -- x: nil | false here; after return, x: string for rest of scope
    end
    print(x:len())  -- x: string
end
```

### `assert` as Refinement

`assert` applies the same narrowing as an `if` check:

```lua
local function requireString(x: unknown)
    assert(type(x) == "string")
    print(x:upper())  -- x: string after assert
end
```

### Tagged Union Narrowing

Discriminate on a shared tag field (see also `type-system.md`):

```lua
type Shape =
    | { kind: "circle", radius: number }
    | { kind: "rect", w: number, h: number }

local function area(s: Shape): number
    if s.kind == "circle" then
        return math.pi * s.radius ^ 2  -- s.radius available
    else
        return s.w * s.h               -- s.w, s.h available
    end
end
```

### Roblox: `IsA` Refinement

Use `IsA` to narrow Roblox `Instance` subtypes:

```lua
local function onDescendant(inst: Instance)
    if inst:IsA("BasePart") then
        print(inst.Size)  -- inst: BasePart here
    end
end
```

---

## OOP Patterns

Luau supports OOP via metatables. The type checker cannot infer `self` types across multiple methods automatically, so explicit annotation is required.

### Recommended Pattern

```lua
--!strict

-- 1. Define the data shape
type AccountData = {
    balance: number,
    name: string,
}

-- 2. Define the class type including the metatable link
type Account = typeof(setmetatable(
    {} :: AccountData,
    {} :: { __index: { deposit: (Account, number) -> (), balance: (Account) -> number } }
))

-- 3. Build the class table
local Account = {}
Account.__index = Account

function Account.new(name: string): Account
    return setmetatable({ balance = 0, name = name } :: AccountData, Account) :: Account
end

-- 4. Annotate self explicitly on each method
function Account.deposit(self: Account, amount: number)
    self.balance += amount
end

function Account.getBalance(self: Account): number
    return self.balance
end
```

### Key Rules

- Always annotate `self` explicitly until Luau restricts `:` syntax methods to share self types automatically (planned but not yet shipped).
- Method definitions like `Account.deposit` are callable with either dot or colon notation — the explicit `self` parameter handles both.
- Constructor inference is permissive without annotations; annotate the return type of `.new`.
- The `typeof(setmetatable(...))` pattern is the canonical way to express the full class type including inherited methods.

### Inheritance

Luau models Roblox class inheritance. A subclass can be passed where the parent type is expected (implicit upcast):

```lua
local part: Part = Instance.new("Part")
local inst: Instance = part  -- OK: Part is a subtype of Instance
```

For userland OOP, simulate inheritance by building a metatable chain and annotating types explicitly. The type checker does not yet infer inheritance from metatable chains in userland code.
