--!strict

local ErrorHandler = require(script.Parent.Parent.ErrorHandler)
local Types = require(script.Parent._Types)


type BaseContext<Value> = Types.BaseContext<Value>
type Context<Value> = Types.Context<Value>
type ContextKind = Types.ContextKind
type ContextKey<Value> = Types.ContextKey<Value>
type ContextValues = Types.ContextValues
type ContextPrivateState = Types.ContextPrivateState
type ContextKeyPrivateState = Types.ContextKeyPrivateState
type ContextStorageEntry = Types.ContextStorageEntry
type LazyProviderEntry = Types.LazyProviderEntry
type LazyValueProvider<Value> = Types.LazyValueProvider<Value>
type DestroyCallback = Types.DestroyCallback

type ContextKeyMetatable = {
	__newindex: (contextKey: ContextKey<unknown>, key: string, value: unknown) -> never,
	__metatable: string,
}


local Records = {}

local contextPrivateStateByHandle: { [BaseContext<unknown>]: ContextPrivateState } = setmetatable({}, {
	__mode = "k",
}) :: any

local contextKeyPrivateStateByHandle: { [ContextKey<unknown>]: ContextKeyPrivateState } = setmetatable({}, {
	__mode = "k",
}) :: any

local contextKeyMeta: ContextKeyMetatable = table.freeze({
	__newindex = function(_: ContextKey<unknown>, key: string)
		ErrorHandler.RaiseUsageError(`ContextKey: '{tostring(key)}' is read-only`)
	end,
	__metatable = "ContextKey",
})


-- ── Handle creation ───────────────────────────────────────────────────────────

function Records.CreateContextHandle(meta: { [string]: any }): BaseContext<unknown>
	return setmetatable({}, meta) :: any
end

function Records.CreateRootContextHandle<Values>(validatedValues: ContextValues, contextMeta: { [string]: any }): Context<Values>
	local contextHandle = Records.CreateContextHandle(contextMeta) :: Context<Values>

	contextPrivateStateByHandle[contextHandle] = Records.CreateRootContextPrivateState(validatedValues)

	return contextHandle
end

function Records.CreateLayerContextHandle<LayerValues>(
	parentContextHandle: BaseContext<unknown>,
	validatedValues: ContextValues,
	cleanupCallback: DestroyCallback?,
	contextMeta: { [string]: any }
): BaseContext<LayerValues>
	local childContextHandle = Records.CreateContextHandle(contextMeta) :: BaseContext<LayerValues>

	contextPrivateStateByHandle[childContextHandle] = Records.CreateLayerContextPrivateState(
		parentContextHandle,
		validatedValues,
		cleanupCallback
	)

	Records.AppendChildContextToParent(parentContextHandle, childContextHandle)

	return childContextHandle
end

function Records.CreateViewContextHandle(
	sourceContextHandle: BaseContext<unknown>,
	visibleKeySet: { [any]: true }?,
	contextMeta: { [string]: any }
): BaseContext<unknown>
	local viewContextHandle = Records.CreateContextHandle(contextMeta)

	contextPrivateStateByHandle[viewContextHandle] = Records.CreateViewContextPrivateState(
		sourceContextHandle,
		visibleKeySet
	)

	Records.AppendChildContextToParent(sourceContextHandle, viewContextHandle)

	return viewContextHandle
end

function Records.CreateContextKeyHandle<Value>(name: string): ContextKey<Value>
	local contextKeyHandle: ContextKey<Value> = setmetatable({}, contextKeyMeta) :: any

	contextKeyPrivateStateByHandle[contextKeyHandle :: any] = {
		Name = name,
	}

	return contextKeyHandle
end


-- ── Private state creation ────────────────────────────────────────────────────

function Records.CreateRootContextPrivateState(validatedValues: ContextValues): ContextPrivateState
	local contextPrivateState = Records.CreateEmptyContextPrivateState("Root")

	Records.StoreValidatedValuesIntoContextPrivateState(contextPrivateState, validatedValues)

	return contextPrivateState
end

function Records.CreateLayerContextPrivateState(
	parentContextHandle: BaseContext<unknown>,
	validatedValues: ContextValues,
	cleanupCallback: DestroyCallback?
): ContextPrivateState
	local contextPrivateState = Records.CreateEmptyContextPrivateState("Layer")

	contextPrivateState.ParentContextHandle = parentContextHandle
	contextPrivateState.CleanupCallback = cleanupCallback

	Records.StoreValidatedValuesIntoContextPrivateState(contextPrivateState, validatedValues)

	return contextPrivateState
end

function Records.CreateViewContextPrivateState(
	sourceContextHandle: BaseContext<unknown>,
	visibleKeySet: { [any]: true }?
): ContextPrivateState
	local contextPrivateState = Records.CreateEmptyContextPrivateState("View")

	contextPrivateState.SourceContextHandle = sourceContextHandle
	contextPrivateState.VisibleKeySet = visibleKeySet
	contextPrivateState.IsMutable = false

	return contextPrivateState
end

function Records.CreateEmptyContextPrivateState(kind: ContextKind): ContextPrivateState
	return {
		Kind = kind,
		ParentContextHandle = nil,
		SourceContextHandle = nil,
		VisibleKeySet = nil,
		IsMutable = true,
		IsDestroyed = false,

		StoredValueByKey = {},
		LazyProviderByKey = {},
		ChildContextHandles = {},

		CleanupCallback = nil,
		DestroyCallbackEntries = {},
	}
end

function Records.CreateStoredValueEntry(value: unknown): ContextStorageEntry
	return {
		Value = value,
	}
end

function Records.CreateLazyProviderEntry(provider: LazyValueProvider<unknown>): LazyProviderEntry
	return {
		Provider = provider,
		IsCurrentlyResolving = false,
	}
end


-- ── Value storage ─────────────────────────────────────────────────────────────

function Records.StoreValidatedValuesIntoContextPrivateState(
	contextPrivateState: ContextPrivateState,
	validatedValues: ContextValues
): ()
	for key, value in validatedValues do
		Records.StoreValueInContextPrivateState(contextPrivateState, key, value)
	end
end

function Records.StoreValueInContextPrivateState(
	contextPrivateState: ContextPrivateState,
	key: unknown,
	value: unknown
): ()
	contextPrivateState.StoredValueByKey[key] = Records.CreateStoredValueEntry(value)
	contextPrivateState.LazyProviderByKey[key] = nil
end

function Records.StoreLazyProviderInContextPrivateState(
	contextPrivateState: ContextPrivateState,
	key: unknown,
	provider: LazyValueProvider<unknown>
): ()
	contextPrivateState.LazyProviderByKey[key] = Records.CreateLazyProviderEntry(provider)
	contextPrivateState.StoredValueByKey[key] = nil
end


-- ── Lookup and validation ─────────────────────────────────────────────────────

function Records.ValueIsContextHandle(value: unknown): boolean
	return Records.GetContextPrivateStateIfValueIsContextHandle(value) ~= nil
end

function Records.ValueIsContextKeyHandle(value: unknown): boolean
	if typeof(value) ~= "table" then
		return false
	end

	return contextKeyPrivateStateByHandle[value :: any] ~= nil
end

function Records.GetContextPrivateStateIfValueIsContextHandle(value: unknown): ContextPrivateState?
	if typeof(value) ~= "table" then
		return nil
	end

	return contextPrivateStateByHandle[value :: any]
end

function Records.GetContextPrivateStateOrRaiseUsageError(
	contextHandle: BaseContext<unknown>,
	usageErrorMessage: string
): ContextPrivateState
	local contextPrivateState = contextPrivateStateByHandle[contextHandle]

	if contextPrivateState ~= nil then
		return contextPrivateState
	end

	return ErrorHandler.RaiseUsageError(usageErrorMessage)
end

function Records.GetLiveContextPrivateStateOrRaiseUsageError(
	contextHandle: BaseContext<unknown>,
	usageErrorMessage: string
): ContextPrivateState
	local contextPrivateState = Records.GetContextPrivateStateOrRaiseUsageError(contextHandle, usageErrorMessage)

	if not contextPrivateState.IsDestroyed then
		return contextPrivateState
	end

	return ErrorHandler.RaiseUsageError(usageErrorMessage)
end

function Records.GetLiveSourceContextPrivateStateOrRaiseUsageError(
	contextPrivateState: ContextPrivateState,
	usageErrorMessage: string
): ContextPrivateState?
	local sourceContextHandle = contextPrivateState.SourceContextHandle

	if sourceContextHandle == nil then
		return nil
	end

	return Records.GetLiveContextPrivateStateOrRaiseUsageError(sourceContextHandle, usageErrorMessage)
end

function Records.GetContextPrivateStateWithoutValidation(
	contextHandle: BaseContext<unknown>
): ContextPrivateState?
	return contextPrivateStateByHandle[contextHandle]
end

function Records.ContextPrivateStateCanSeeKey(contextPrivateState: ContextPrivateState, key: unknown): boolean
	local visibleKeySet = contextPrivateState.VisibleKeySet
	return visibleKeySet == nil or visibleKeySet[key] == true
end


-- ── Structural helpers ────────────────────────────────────────────────────────

function Records.AppendChildContextToParent(
	parentContextHandle: BaseContext<unknown>,
	childContextHandle: BaseContext<unknown>
): ()
	local parentContextPrivateState = contextPrivateStateByHandle[parentContextHandle]

	if parentContextPrivateState ~= nil and not parentContextPrivateState.IsDestroyed then
		table.insert(parentContextPrivateState.ChildContextHandles, childContextHandle)
	end
end

function Records.GetReadableKeyName(key: unknown): string
	if typeof(key) == "string" then
		return key
	end

	local contextKeyPrivateState = contextKeyPrivateStateByHandle[key :: any]

	if contextKeyPrivateState ~= nil then
		return contextKeyPrivateState.Name
	end

	return "<unknown>"
end


return table.freeze(Records)
