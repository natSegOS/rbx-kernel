CoreAPI Kernel Code Constitution

This document is the enforceable standard for CoreAPI Kernel modules.

It is a constitution, not a tutorial.

Rules are ordered by authority:

1. Constitutional rules: never violate.
2. Structural rules: define module organization.
3. Typing rules: define Luau type architecture.
4. Runtime rules: define error, scheduling, lifecycle, and callback behavior.
5. Style rules: define readability and visual structure.
6. Review checklist: final acceptance gate.

When rules conflict, the earlier section wins.

⸻

1. Constitutional Rules

These rules are mandatory for every Kernel module.

1.1 One Module, One Responsibility

Each module owns exactly one primary concept.

Module	Owns
ErrorHandler	runtime failure routing
Connection	subscription lifecycle handles
Scheduler	time, deferral, frame stepping, scheduling drivers
Context	hierarchical dependency scope
Signal	push-based event streams
Store	persistent reactive state
Task	structured async and cancellation
Rule	effect orchestration and admission policy
FSM	hierarchical state transitions

A module must not reimplement another module’s responsibility.

Examples:

* callback failure routing belongs to ErrorHandler;
* lifecycle handles belong to Connection;
* timers and deferral belong to Scheduler;
* reactive events belong to Signal;
* persistent state belongs to Store;
* cancellation belongs to Task;
* scoped dependencies belong to Context.

1.2 High-Level Algorithm Must Remain Visible

A reader must be able to understand the public operation flow from the parent module.

Do not hide primary behavior behind opaque forwarding.

Bad:

function Context.Root(values)
    return Runtime.Root(values)
end

Good:

function Context.Root<Values>(values: Values?): Context<Values>
    Validation.ensureRootValuesAreNilOrTable(values, "Context.Root")
    local rootContextRecord = Records.createRootContextRecord()
    if values ~= nil then
        Records.provideRootValues(rootContextRecord, values)
    end
    return Records.createContextHandle(rootContextRecord)
end

The parent may delegate mechanisms. It must not erase the algorithm.

1.3 Minimal Optimal Decomposition

Create the fewest child modules required to make the module skimmable and intuitive.

Do not split by template.

Do not split by line count alone.

Do not keep a giant file when stable concepts clearly deserve separation.

A child module is justified only if it improves information architecture.

1.4 No Duplicate Public Implementations

Every public API has exactly one authoritative implementation.

No adapters that shadow existing methods.

No duplicated DefaultPolicy, ValidatePolicy, New, Destroy, or method implementations across parent and helper modules.

Forwarding is allowed only when it is direct, obvious, and does not hide the primary algorithm.

1.5 Strict Luau Only

Every production Kernel file starts with:

--!strict

No --!nocheck.

No --!nonstrict.

1.6 No Fake Type Safety

Do not use casts, any, or recursive generic tricks to pretend Luau guarantees something it does not.

Design the type architecture around Luau’s actual limitations.

1.7 Runtime Callback Failures Route Through ErrorHandler

User-provided runtime callback failures must route through ErrorHandler, unless the module’s documented domain semantics explicitly treat failure as result state.

Examples that route through ErrorHandler:

* signal listeners;
* store subscribers;
* cleanup callbacks;
* scheduler callbacks;
* equality callbacks;
* derive callbacks;
* rule effects unless handled by rule-local policy;
* FSM guards/enter/exit/update/tracer callbacks.

Exception:

* task body failure settles a Task as Errored because that is the domain result.

1.8 Roblox Primitives Are Isolated

High-level modules must not call these directly:

task.defer
task.delay
task.cancel
RunService.Heartbeat
time

Use Scheduler.

Only Scheduler owns direct Roblox scheduling primitives.

⸻

2. Module Hierarchy Rules

2.1 _Types Is the Only Standard Child Module

_Types is the only standardized helper module name.

Use _Types when:

* multiple child modules need shared types;
* public types need clean re-exporting;
* recursive generic structure must be centralized;
* record types are large enough to distract from implementation flow.

_Types must declare types directly.

It must not merely re-export types from runtime/helper modules.

Bad:

local Runtime = require(script.Parent._Runtime)
export type Policy = Runtime.Policy

Good:

export type Policy = {
    Trace: boolean,
    Tag: string?,
}

2.2 All Other Child Modules Must Earn Their Existence

No helper module names are prescribed except _Types.

Create other child modules only when the module’s actual concepts demand them.

A valid child module has:

* a predictable name;
* a real domain concept;
* enough related logic to justify the file;
* low enough coupling that separation reduces cognitive load.

2.3 Avoid Vague Helper Names

Avoid these unless there is exceptional justification:

_Helpers
_Utils
_Common
_Shared
_Misc
_Runtime
_Core
_Manager
_Internal
_Stuff

Prefer names that describe the concept, not its privateness.

Bad:

_Runtime

Better when accurate:

_Settlement
_Cancellation
_Transitions
_Replay
_Records

Only use such names if they are truly the best information architecture.

2.4 Parent Module Responsibilities

The parent module owns:

* public API visibility;
* public constants;
* public constructors;
* public method algorithms at a high level;
* imports of helper modules;
* public type re-exports.

The parent module must remain useful to read.

It must not become a pure pass-through facade.

2.5 Child Module Responsibilities

Child modules own mechanisms, not public meaning.

Good child responsibilities:

* private record storage;
* typed key construction;
* replay buffering;
* dependency lookup;
* destruction traversal;
* transition path computation;
* queue admission;
* cancellation propagation.

Bad child responsibilities:

* Runtime.Require that hides the whole public method;
* generic Helpers.process;
* forwarding-only wrappers;
* one-function files without a major conceptual boundary.

2.6 Correct Roblox Studio Require Paths

Parent requiring child:

local Types = require(script._Types)

Child requiring sibling child:

local Types = require(script.Parent._Types)

Child requiring Kernel sibling:

local ErrorHandler = require(script.Parent.Parent.ErrorHandler)

Never use script.Parent.ErrorHandler from a child module under another module.

⸻

3. Luau Typing Rules

3.1 Exported Types Require a Module Alias

Good:

local Types = require(script._Types)
export type Signal<T> = Types.Signal<T>

Bad:

export type Signal<T> = require(script._Types).Signal<T>

Do not inline require(...) in type references.

3.2 Prefer unknown at Trust Boundaries

Use unknown for untrusted inputs.

Refine before use.

Good:

function IsStore(value: unknown): boolean
    return storeRecords[value] ~= nil
end

Use any only when there is a specific, justified reason.

3.3 Recursive Generic Self-References Must Preserve Exact Parameters

Inside a recursive generic type, self-references must use exactly the same generic arguments.

If defining:

type MyType<A> = {
    ...
}

then recursive references inside that shape must be exactly:

MyType<A>

Not:

MyType<any>
MyType<B>
MyType<{ A }>
MyType<A & B>
MyType<A | B>

Even if the new type contains A, it is not exactly A.

For multiple generics, all parameters must match exactly.

If defining:

type Result<Value, Error> = {
    ...
}

then recursive references must be:

Result<Value, Error>

not any altered combination.

3.4 Use Base/Full Type Split for Generic-Changing Methods

When a handle has methods that preserve its generic and methods that change its generic, split the type.

Pattern:

type BaseSignal<Value> = {
    Destroy: (self: BaseSignal<Value>) -> (),
    IsDestroyed: (self: BaseSignal<Value>) -> boolean,
}
type Signal<Value> = BaseSignal<Value> & {
    Map: <NewValue>(
        self: Signal<Value>,
        mapper: (Value) -> NewValue
    ) -> BaseSignal<NewValue>,
}

Stable self methods go in BaseSignal<Value>.

Generic-changing methods go in Signal<Value> and return a base type with the new generic.

Do not cast around this limitation.

Do not use MyType<any> as a fake universal self-reference.

3.5 Preserve Input Types When Meaningful

Avoid unnecessary <any> in public constructors.

Prefer:

function Context.Root<Values>(values: Values): Context<Values>

over:

function Context.Root(values: { [any]: any }): Context<any>

Preserve input type information when it improves inference and does not overpromise.

3.6 Typed Keys Drive Dependency Inference

For dependency-injection APIs, typed keys are the most reliable inference mechanism.

Preferred shape:

type ContextKey<Value> = ...
Require: <Value>(
    self: Context<RootValues>,
    key: ContextKey<Value>
) -> Value

Then:

local PlayerKey: Context.ContextKey<Player> = Context.Key("Player")
local player = context:Require(PlayerKey) -- Player

Do not rely primarily on arbitrary runtime table keys for precise inference.

String-key inference may be ergonomic, but typed keys should be the foundation.

3.7 Enum Tables Need Explicit Literal Preservation

Luau can widen enum table values unexpectedly.

Define:

1. a literal union type;
2. a typed enum-table shape;
3. explicit singleton constants;
4. equality-based validation for untrusted values.

Pattern:

export type Concurrency = "Exhaust" | "Merge" | "Concat" | "Switch"
export type ConcurrencySet = {
    Exhaust: "Exhaust",
    Merge: "Merge",
    Concat: "Concat",
    Switch: "Switch",
}
local Exhaust: "Exhaust" = "Exhaust"
local Merge: "Merge" = "Merge"
local Concat: "Concat" = "Concat"
local Switch: "Switch" = "Switch"
local Concurrency: ConcurrencySet = table.freeze({
    Exhaust = Exhaust,
    Merge = Merge,
    Concat = Concat,
    Switch = Switch,
})

Public parameters should use the union type, not string.

3.8 Casts Must Be Local and Justified

Allowed casts:

* after runtime validation;
* opaque handle internals;
* narrow Luau limitation workarounds with clear invariants.

Disallowed:

value :: any :: TargetType

without a real validation boundary.

⸻

4. Runtime Semantics Rules

4.1 Usage Errors Raise Immediately

Usage errors are developer mistakes.

Examples:

* invalid argument type;
* destroyed handle usage;
* invalid policy;
* invalid receiver;
* readonly mutation;
* missing required configuration.

Raise immediately with clear API-prefixed messages.

Example:

error("Signal.Connect: listener must be a function", 2)

4.2 Runtime Failures Route Through ErrorHandler

Runtime failures come from user callbacks or external runtime behavior.

Route them through ErrorHandler unless the module explicitly models failure as a result state.

Do not warn/swallow/collect manually outside ErrorHandler.

4.3 pcall Is Not an Error Policy

Allowed pcall uses:

* inside ErrorHandler.Protect;
* task body settlement;
* try/finally state restoration followed by ErrorHandler.Report or documented rethrow;
* protecting reporter/tracer/finalizer callbacks before routing.

Bad:

local ok, err = pcall(callback)
if not ok then
    warn(err)
end

4.4 Lifecycle Operations Are Idempotent

These should be safe to call repeatedly unless documented otherwise:

Disconnect
Destroy
Cancel
Disable
Clear

Cleanup callbacks should be consumed before invocation when reentrancy is possible.

4.5 Scheduling Goes Through Scheduler

Use:

Scheduler.Defer
Scheduler.Delay
Scheduler.Cancel
Scheduler.Now
Scheduler.OnStep

Do not call Roblox scheduling primitives directly from high-level modules.

4.6 Sentinels Represent Explicit Absence

Do not rely on nil for required table fields.

If absence is meaningful, use a frozen sentinel.

Example:

Error = ErrorHandler.NoError

not:

Error = nil

⸻

5. Style and Readability Rules

5.1 Public APIs Visually Dominate

Use explicit module methods:

function Store.Value<T>(initialValue: T, options: ValueOptions<T>?): WritableStore<T>

Avoid assigning local helper functions into the public table unless necessary.

5.2 Names Must Explain Intent

Prefer long, specific names.

Bad:

run
check
walk
fn
cb
rec

Good:

resolveLazyProviderValueForKey
ensureSignalCanBeFired
scheduleReplayValuesForNewListener
cancelModeTaskGroupBecauseModeExited

Short names are allowed only for strongly conventional local cases such as i, dt, x, y, or tightly scoped ok.

5.3 Helpers Encode Invariants

Helpers exist to name domain concepts, not merely to reduce lines.

Good helper categories:

* validation invariant;
* normalization boundary;
* traversal algorithm;
* cleanup sequence;
* scheduling policy;
* type-safe record access.

Bad helpers:

doStuff
process
handle
runIt

5.4 Whitespace Is Semantic

Use blank lines between conceptual steps.

Good:

local storeRecord = Records.getStoreRecordOrRaiseUsageError(self, "Store.Set")
Validation.ensureStoreCanBeWritten(storeRecord, "Store.Set")
if Equality.valuesAreEqual(storeRecord, storeRecord.Value, nextValue) then
    return
end
Records.setStoreValue(storeRecord, nextValue)
Notifications.scheduleStoreForNotification(storeRecord)

Do not cram unrelated operations together.

5.5 Comments Explain Architecture, Not Confusion

Comments are for:

* module-level architectural intent;
* non-obvious invariants;
* Luau limitation workarounds;
* runtime behavior contracts.

Comments are not for explaining unclear names.

Rename instead.

⸻

6. Documentation Rules

Every public module should have professional API documentation.

Documentation must include:

* purpose;
* placement path;
* design goals;
* relationship to other Kernel modules;
* exported types;
* constants;
* constructors;
* methods;
* parameters;
* return values;
* usage errors;
* runtime error behavior;
* complex behavior;
* gotchas;
* best practices;
* complete examples;
* summary.

Documentation must match implementation exactly.

Do not document aspirational APIs.

⸻

7. Final Acceptance Checklist

A module passes only if all checks pass.

Architecture

* One primary responsibility.
* No reimplementation of another Kernel module’s responsibility.
* Dependencies are necessary and not excessive.
* Public algorithm remains visible.
* Decomposition is minimal and intuitive.
* No vague helper modules except with exceptional justification.
* No duplicate public implementations.

Types

* Every file is --!strict.
* _Types exists when shared type architecture needs it.
* _Types declares types directly.
* Exported types use required aliases.
* unknown is used at trust boundaries.
* any is rare and justified.
* Recursive generic exactness is respected.
* Base/full split is used for generic-changing methods.
* Enum values preserve singleton literal types.
* Casts are local and justified.

Runtime

* Usage errors raise immediately.
* Runtime callback failures route through ErrorHandler.
* pcall is not used as ad-hoc error policy.
* Lifecycle operations are idempotent.
* Scheduling uses Scheduler.
* Sentinels are used for explicit absence.

Readability

* Public APIs visually dominate.
* Names are specific and semantic.
* Helpers encode invariants.
* Whitespace reflects conceptual hierarchy.
* Comments explain architecture, not unclear code.

Documentation

* Docs match code.
* Parameters and return values are complete.
* Usage errors are documented.
* Runtime behavior is documented.
* Gotchas and complex cases are documented.

⸻

8. Final Standard

A beautified Kernel module is a minimal, type-honest, runtime-consistent, skimmable infrastructure artifact whose structure exposes the high-level algorithm while encapsulating only the mechanisms that genuinely improve comprehension.
