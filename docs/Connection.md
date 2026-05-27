# Connection

## Purpose

Connection is an opaque, disposable handle that represents an active subscription or registration. Every kernel API that accepts a callback and can be undone returns a Connection. Disconnecting releases the registration and invokes the cleanup callback exactly once. The handle remains valid (but permanently disconnected) after disconnect, so callers can inspect `Connected` without holding a separate boolean.

## Import

```luau
local Connection = require(path.to.Connection)
```

## Design goals

- Single-use cleanup: the callback fires at most once, even under reentrant disconnect.
- Opaque identity: `getmetatable(connection)` returns the string `"Connection"`, preventing external introspection.
- Safe after disconnect: reading `Connected` and calling `Disconnect` on an already-disconnected handle are always safe.

## Relationship to other modules

Connection is the lowest-level lifecycle handle in the kernel. Signal, Store, Scheduler, Rule, and Task all return Connections from their subscription APIs. ErrorHandler routes cleanup-callback failures.

## Types

### `Connection`
```luau
export type Connection = {
    Connected: boolean,
    Disconnect: (self: Connection) -> (),
}
```
The public handle shape. Both fields are read-only at runtime — mutation attempts raise a usage error.

### `DisconnectCallback`
```luau
export type DisconnectCallback = () -> ()
```
The cleanup function invoked when the connection is disconnected for the first time. Failures inside this callback route through `ErrorHandler.Report({ Module = "Connection", Phase = "Disconnect", ... })`.

## Public API

### `Connection.New(disconnectCallback: DisconnectCallback?): Connection`

**Description** — Creates a new, connected handle. When `Disconnect` is called for the first time, `disconnectCallback` is invoked exactly once. Passing `nil` creates a handle with no cleanup work; it is still fully valid and can be disconnected safely. The handle starts connected — `Connected` is `true` immediately after `New`.

**Arguments**
| Name | Type | Default | Constraints |
|---|---|---|---|
| `disconnectCallback` | `DisconnectCallback?` | `nil` | Must be a function or `nil`. |

**Returns** — A new `Connection` handle. The handle is immediately connected (`Connected == true`). The metatable is frozen and branded `"Connection"`.

**Errors**
- Raises `"Connection.New: disconnectCallback must be a function or nil"` if `disconnectCallback` is any non-nil non-function value.

**Example**
```luau
local Connection = require(path.to.Connection)

local cleanupRan = false
local conn = Connection.New(function()
    cleanupRan = true
end)

print(conn.Connected) -- true
print(cleanupRan)     -- false
```

---

### `Connection.IsConnection(value: unknown): boolean`

**Description** — Returns `true` if `value` is a handle created by `Connection.New`, regardless of whether it has been disconnected. Returns `false` for any other value, including tables that resemble connections structurally. This is a brand check, not a shape check.

**Arguments**
| Name | Type | Default | Constraints |
|---|---|---|---|
| `value` | `unknown` | — | Any value; never raises. |

**Returns** — `true` if `value` is a live or disconnected Connection handle; `false` otherwise.

**Errors** — None. Safe to call with any argument including `nil`.

**Example**
```luau
local Connection = require(path.to.Connection)

local conn = Connection.New()

print(Connection.IsConnection(conn))          -- true
print(Connection.IsConnection("not a conn"))  -- false
print(Connection.IsConnection(nil))           -- false

conn:Disconnect()
print(Connection.IsConnection(conn)) -- still true after disconnect
```

---

## Instance API

### `connection.Connected: boolean`

**Description** — `true` while the connection has not yet been disconnected. Becomes `false` immediately when `Disconnect` is called — before `disconnectCallback` runs — so the callback can read `Connected` on its own handle safely. This field is computed on read; it reflects the actual internal state. Assigning to it raises a usage error.

**Returns** — `boolean`. `true` if connected; `false` if disconnected.

**Errors**
- Raises `"Connection: 'Connected' is read-only"` if you attempt to assign to this field.

**Example**
```luau
local conn = Connection.New(function()
    -- Connected is already false here
    print("callback sees Connected:", conn.Connected) -- false
end)

print(conn.Connected) -- true
conn:Disconnect()
print(conn.Connected) -- false
```

---

### `connection:Disconnect(): ()`

**Description** — Disconnects the connection if it is still connected. Safe to call any number of times — calls after the first are no-ops. Before invoking the cleanup callback, `Connected` is set to `false` and the callback reference is cleared, so reentrant calls to `Disconnect` from within the callback are harmless. Cleanup callback failures route through `ErrorHandler.Report({ Module = "Connection", Phase = "Disconnect", ... })`.

**Arguments** — None (besides the implicit receiver).

**Returns** — Nothing.

**Errors**
- Raises `"Connection.Disconnect: invalid connection"` if called on a value that is not a Connection handle (not created by `Connection.New`).
- Cleanup callback failures route through `ErrorHandler` rather than propagating to the caller.

**Example**
```luau
local calls = 0
local conn = Connection.New(function()
    calls += 1
end)

conn:Disconnect() -- calls becomes 1
conn:Disconnect() -- no-op; calls stays 1
conn:Disconnect() -- no-op

print(calls) -- 1
```

---

## Lifecycle behavior

A connection starts connected. Once disconnected it stays disconnected permanently — there is no reconnect operation. The handle itself is not garbage collected by the module; the caller is responsible for releasing references once cleanup is complete.

Destroying a connection handle (allowing it to be garbage collected) without calling `Disconnect` does **not** guarantee the cleanup callback runs — always call `Disconnect` explicitly when cleanup is required.

## Error behavior

- Read access to any field other than `Connected` and `Disconnect` returns `nil`.
- Write access to any field raises: `"Connection: '<field>' is read-only"`.
- `Disconnect` on a value that is not a Connection handle raises: `"Connection.Disconnect: invalid connection"`.
- `Connection.New` with a non-function, non-nil `disconnectCallback` raises: `"Connection.New: disconnectCallback must be a function or nil"`.
- Cleanup callback failures route through `ErrorHandler.Protect` and never propagate to the `Disconnect` caller.

## Nil behavior

`disconnectCallback` may be `nil`. The resulting connection behaves identically to one with a callback except that no cleanup function is stored or invoked on disconnect.

## Parallel Luau

Connection's internal state is stored in a module-level weak-keyed table. All Connection operations — `New`, `Disconnect`, and reading `Connected` — are **not safe to call from a parallel-phase coroutine** (`task.desynchronize()`). The cleanup callback itself may touch DataModel state and will fail if invoked from a parallel worker. Call `Disconnect` only from the serial (main-thread) phase.

The `disconnectCallback` passed to `Connection.New` is called through `ErrorHandler.Protect({ Module = "Connection", Phase = "Disconnect" })`, meaning the **active global `ErrorHandler` policy** applies to its failures. If `Policy.Throw` is active (the default), a cleanup callback that errors will re-throw at the `Disconnect` call site.

## Not implemented / intentionally omitted

- Reconnect: not supported. Create a new connection instead.
- GC-triggered cleanup: not guaranteed. Dispose explicitly. Allowing a Connection to be garbage collected without calling `Disconnect` silently leaks any associated subscription.
- Metatable access: `getmetatable(connection)` returns the protected string `"Connection"` rather than the actual metatable, preventing external introspection.
- Multiple cleanup callbacks per connection: use a closure to compose multiple cleanup operations.

## Summary

```luau
local Connection = require(path.to.Connection)

-- With cleanup
local conn = Connection.New(function()
    print("cleaned up")
end)

print(conn.Connected) -- true
conn:Disconnect()     -- prints "cleaned up"
print(conn.Connected) -- false
conn:Disconnect()     -- no-op

-- Without cleanup
local noop = Connection.New()
noop:Disconnect()     -- safe; does nothing

-- Identity check
print(Connection.IsConnection(conn))  -- true (even after disconnect)
print(Connection.IsConnection("x"))   -- false
```
