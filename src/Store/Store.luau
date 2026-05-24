--!strict

local Connection = require(script.Parent.Connection)
local ErrorHandler = require(script.Parent.ErrorHandler)
local Scheduler = require(script.Parent.Scheduler)
local Signal = require(script.Parent.Signal)

local Notifications = require(script._Notifications)
local Records = require(script._Records)
local Types = require(script._Types)
local Validation = require(script._Validation)

export type ReadableStore<Value> = Types.ReadableStore<Value>
export type WritableStore<Value> = Types.WritableStore<Value>
export type SubscribeOptions = Types.SubscribeOptions
export type ValueOptions<Value> = Types.ValueOptions<Value>
export type DeriveOptions<Value> = Types.DeriveOptions<Value>
export type RestoreOptions = Types.RestoreOptions
export type Snapshot = Types.Snapshot
export type History<Value> = Types.History<Value>

type SubscriberRecord = Types.SubscriberRecord
type StoreRecord = Types.StoreRecord

-- Public module table — constructors + module-level functions
local Store = {}

-- Instance methods table — every method callable on a store handle
local Methods = {}

-- Module-level metatable shared by all store handles
local storeMeta = table.freeze({
	__index = Methods,
	__newindex = function(_: any, key: string): ()
		ErrorHandler.RaiseUsageError(`Store: '{tostring(key)}' is read-only`)
	end,
	__metatable = "Store",
})


-- ── Instance methods ──────────────────────────────────────────────────────────

function Methods:Get(): any
	return Records.GetRequiredStoreRecord(self, "Store.Get: store is destroyed").Value
end

function Methods:Set(value: any): ()
	local storeRecord = Records.GetRequiredStoreRecord(self, "Store.Set: store is destroyed")

	if storeRecord.Kind == "readonly" then
		ErrorHandler.RaiseUsageError("Store.Set: store is read-only")
	end

	if storeRecord.Kind ~= "value" then
		ErrorHandler.RaiseUsageError("Store.Set: only writable stores support Set")
	end

	local oldValue = storeRecord.Value

	if Notifications.StoreValuesAreEqual(storeRecord, oldValue, value) then
		return
	end

	storeRecord.Value = value

	local derivedConsumers = storeRecord.DerivedConsumers

	if derivedConsumers ~= nil then
		for _, derivedConsumer in derivedConsumers do
			Notifications.RecomputeDerivedStore(derivedConsumer)
		end
	end

	Notifications.MarkStoreDirty(self, oldValue)
end

function Methods:Update(updater: any): ()
	local storeRecord = Records.GetRequiredStoreRecord(self, "Store.Update: store is destroyed")

	if type(updater) ~= "function" then
		ErrorHandler.RaiseUsageError("Store.Update: updater must be a function")
	end

	Methods.Set(self, updater(storeRecord.Value))
end

function Methods:Subscribe(listener: any, options: any?): Connection.Connection
	local storeRecord = Records.GetRequiredStoreRecord(self, "Store.Subscribe: store is destroyed")

	if type(listener) ~= "function" then
		ErrorHandler.RaiseUsageError("Store.Subscribe: listener must be a function")
	end

	local immediate, deferred = Validation.GetValidatedSubscribeOptions(options)

	local subscriberRecord: SubscriberRecord = {
		Connected = true,
		Listener = listener,
	}

	Records.AppendToSubscribers(storeRecord, subscriberRecord)

	local connection = Connection.New(function()
		subscriberRecord.Connected = false
	end)

	if immediate and not deferred then
		ErrorHandler.Protect(function()
			listener(storeRecord.Value, nil)
		end, "Store", "Subscribe")
	elseif immediate and deferred then
		local currentValue = storeRecord.Value

		Scheduler.Defer(function()
			if subscriberRecord.Connected then
				ErrorHandler.Protect(function()
					listener(currentValue, nil)
				end, "Store", "Subscribe")
			end
		end)
	end

	return connection
end

function Methods:Changed(): any
	local storeRecord = Records.GetRequiredStoreRecord(self, "Store.Changed: store is destroyed")

	if storeRecord.ChangedSignal == nil then
		storeRecord.ChangedSignal = Signal.New()
	end

	return storeRecord.ChangedSignal
end

function Methods:Map(picker: any, equals: any?): any
	return Store.Select(self, picker, equals)
end

function Methods:Equals(equals: any): any
	Records.GetRequiredStoreRecord(self, "Store.Equals: store is destroyed")

	if type(equals) ~= "function" then
		ErrorHandler.RaiseUsageError("Store.Equals: equals must be a function")
	end

	local sourceStore = self

	return Store.Derive(function(): any
		return Records.GetRequiredStoreRecord(sourceStore, "Store.Equals: source store destroyed").Value
	end, { sourceStore }, {
		Equals = equals,
	})
end

function Methods:Name(): string?
	local storeRecord = Records.GetStoreRecord(self)

	if storeRecord == nil or storeRecord.Destroyed then
		return nil
	end

	return storeRecord.Name
end

function Methods:Deps(): { any }
	local storeRecord = Records.GetStoreRecord(self)

	if storeRecord == nil or storeRecord.Destroyed or storeRecord.Dependencies == nil then
		return {}
	end

	return table.clone(storeRecord.Dependencies)
end

function Methods:Wait(): (any, any)
	local storeRecord = Records.GetRequiredStoreRecord(self, "Store.Wait: store destroyed")

	if not coroutine.isyieldable() then
		ErrorHandler.RaiseUsageError("Store.Wait: must be called from a yieldable coroutine")
	end

	local waitingThread = coroutine.running() :: thread

	Records.AppendToWaiters(storeRecord, {
		Thread = waitingThread,
	})

	local resumedSuccessfully, newValue, oldValue = coroutine.yield()

	if not resumedSuccessfully then
		ErrorHandler.RaiseUsageError("Store.Wait: store destroyed")
	end

	return newValue, oldValue
end

function Methods:DisconnectAll(): ()
	local storeRecord = Records.GetStoreRecord(self)

	if storeRecord == nil then
		return
	end

	local subscribers = storeRecord.Subscribers

	if subscribers ~= nil then
		for _, subscriberRecord in subscribers do
			subscriberRecord.Connected = false
		end

		storeRecord.Subscribers = nil
	end
end

function Methods:IsDestroyed(): boolean
	local storeRecord = Records.GetStoreRecord(self)
	return storeRecord == nil or storeRecord.Destroyed
end

function Methods:Destroy(): ()
	local storeRecord = Records.GetStoreRecord(self)

	if storeRecord == nil or storeRecord.Destroyed then
		return
	end

	storeRecord.Destroyed = true

	local derivedConsumers = storeRecord.DerivedConsumers

	if derivedConsumers ~= nil then
		storeRecord.DerivedConsumers = nil

		for _, derivedConsumer in derivedConsumers do
			derivedConsumer:Destroy()
		end
	end

	local subscribers = storeRecord.Subscribers

	if subscribers ~= nil then
		storeRecord.Subscribers = nil

		for _, subscriberRecord in subscribers do
			subscriberRecord.Connected = false
		end
	end

	local waiters = storeRecord.Waiters

	if waiters ~= nil then
		storeRecord.Waiters = nil

		for _, waiterRecord in waiters do
			local waitingThread = waiterRecord.Thread

			Scheduler.Defer(function()
				coroutine.resume(waitingThread, false, nil, nil)
			end)
		end
	end

	if storeRecord.ChangedSignal ~= nil then
		storeRecord.ChangedSignal:Destroy()
		storeRecord.ChangedSignal = nil
	end

	if storeRecord.Name ~= nil then
		Records.ForgetNamedStoreIfStillRegistered(storeRecord.Name, self)
	end

	local dependencies = storeRecord.Dependencies

	if dependencies ~= nil then
		storeRecord.Dependencies = nil

		for _, dependencyStore in dependencies do
			Records.DetachDerivedConsumerFromDependency(dependencyStore, self)
		end
	end
end


-- ── Constructors ──────────────────────────────────────────────────────────────

function Store.Value<Value>(initialValue: Value, options: ValueOptions<Value>?): WritableStore<Value>
	local valueOptions = Validation.GetValidatedValueOptions("Store.Value", options)

	Validation.EnsureNameCanBeRegistered("Store.Value", valueOptions.Name, valueOptions.ReplaceName)

	local storeHandle = Records.CreateStoreHandle("value", storeMeta)
	local storeRecord = Records.GetRequiredStoreRecord(storeHandle, "Store.Value: failed to create store")

	storeRecord.Value = initialValue
	storeRecord.Name = valueOptions.Name
	storeRecord.Equals = valueOptions.Equals

	if valueOptions.Name ~= nil then
		Records.RegisterNamedStore(valueOptions.Name, storeHandle)
	end

	return storeHandle :: WritableStore<Value>
end

function Store.Const<Value>(value: Value): ReadableStore<Value>
	local storeHandle = Records.CreateStoreHandle("const", storeMeta)
	local storeRecord = Records.GetRequiredStoreRecord(storeHandle, "Store.Const: failed to create store")

	storeRecord.Value = value

	return storeHandle :: ReadableStore<Value>
end

function Store.Derive<Value>(
	computeValue: () -> Value,
	dependencies: { ReadableStore<any> },
	options: DeriveOptions<Value>?
): ReadableStore<Value>
	if type(computeValue) ~= "function" then
		ErrorHandler.RaiseUsageError("Store.Derive: compute must be a function")
	end

	local dependencyHandles = Validation.EnsureDependencyArrayIsValid(
		"Store.Derive",
		dependencies,
		function(index: number): string
			return `Store.Derive: dep at index {index} is not a live Store`
		end
	)

	local valueOptions = Validation.GetValidatedValueOptions("Store.Derive", options)

	Validation.EnsureNameCanBeRegistered("Store.Derive", valueOptions.Name, valueOptions.ReplaceName)

	local initialComputeSucceeded, initialValueOrError = pcall(computeValue)

	if not initialComputeSucceeded then
		ErrorHandler.RaiseUsageError(`Store.Derive: initial compute failed: {tostring(initialValueOrError)}`)
	end

	local initialValue = initialValueOrError :: Value
	local storeHandle = Records.CreateStoreHandle("derived", storeMeta)
	local storeRecord = Records.GetRequiredStoreRecord(storeHandle, "Store.Derive: failed to create store")

	storeRecord.Value = initialValue
	storeRecord.Compute = computeValue :: () -> any
	storeRecord.Name = valueOptions.Name
	storeRecord.Equals = valueOptions.Equals

	local deps: { any } = {}

	for dependencyIndex, dependencyStore in dependencyHandles do
		deps[dependencyIndex] = dependencyStore

		local dependencyRecord = Records.GetRequiredStoreRecord(
			dependencyStore,
			"Store.Derive: dependency was destroyed"
		)

		Records.AppendToDerivedConsumers(dependencyRecord, storeHandle)
	end

	storeRecord.Dependencies = deps

	if valueOptions.Name ~= nil then
		Records.RegisterNamedStore(valueOptions.Name, storeHandle)
	end

	return storeHandle :: ReadableStore<Value>
end

function Store.Select<InputValue, SelectedValue>(
	sourceStore: ReadableStore<InputValue>,
	selectValue: (InputValue) -> SelectedValue,
	valuesAreEqual: ((SelectedValue, SelectedValue) -> boolean)?
): ReadableStore<SelectedValue>
	Validation.EnsureValueIsLiveStore(sourceStore, "Store.Select: source must be a live Store")

	if type(selectValue) ~= "function" then
		ErrorHandler.RaiseUsageError("Store.Select: picker must be a function")
	end

	if valuesAreEqual ~= nil and type(valuesAreEqual) ~= "function" then
		ErrorHandler.RaiseUsageError("Store.Select: equals must be a function or nil")
	end

	local capturedSourceStore = sourceStore

	return Store.Derive(function(): SelectedValue
		local sourceRecord = Records.GetRequiredStoreRecord(
			capturedSourceStore,
			"Store.Select: source must be a live Store"
		)

		return selectValue(sourceRecord.Value :: InputValue)
	end, { sourceStore :: ReadableStore<any> }, if valuesAreEqual ~= nil then {
		Equals = valuesAreEqual :: (any, any) -> boolean,
	} else nil)
end

function Store.Combine(values: { [any]: ReadableStore<any> }): ReadableStore<{ any }>
	if type(values) ~= "table" then
		ErrorHandler.RaiseUsageError("Store.Combine: input must be a table")
	end

	local inputValues = values :: { [any]: any }
	local entryCount = 0

	for _ in inputValues do
		entryCount += 1
	end

	if entryCount == 0 then
		ErrorHandler.RaiseUsageError("Store.Combine: input must not be empty")
	end

	local arrayLength = #(inputValues :: { any })
	local inputIsArray = entryCount == arrayLength and arrayLength > 0
	local dependencies = {}

	if inputIsArray then
		for index = 1, arrayLength do
			local entryStore = inputValues[index]
			Validation.EnsureValueIsLiveStore(entryStore, `Store.Combine: entry at index {index} is not a live Store`)
			dependencies[index] = entryStore
		end

		return Store.Derive(function(): { any }
			local combinedValues = table.create(#dependencies)

			for index, dependencyStore in dependencies do
				combinedValues[index] = Records.GetRequiredStoreRecord(dependencyStore, "Store.Combine: dependency destroyed").Value
			end

			return combinedValues
		end, dependencies :: { ReadableStore<any> })
	end

	local keys = {}
	local storesByKey = {}

	for key, entryStore in inputValues do
		Validation.EnsureValueIsLiveStore(entryStore, `Store.Combine: value for key '{tostring(key)}' is not a live Store`)
		table.insert(keys, key)
		table.insert(dependencies, entryStore)
		storesByKey[key] = entryStore
	end

	return Store.Derive(function(): { any }
		local combinedValues = {}

		for _, key in keys do
			combinedValues[key] = Records.GetRequiredStoreRecord(storesByKey[key], "Store.Combine: dependency destroyed").Value
		end

		return combinedValues
	end, dependencies :: { ReadableStore<any> })
end

function Store.AllTruthy(stores: { ReadableStore<any> }): ReadableStore<boolean>
	local storeArray = Validation.EnsureStoreArrayIsValid("Store.AllTruthy", stores)

	return Store.Derive(function(): boolean
		for _, storeHandle in storeArray do
			if not Records.GetRequiredStoreRecord(storeHandle, "Store.AllTruthy: dependency destroyed").Value then
				return false
			end
		end

		return true
	end, storeArray :: { ReadableStore<any> })
end

function Store.AnyTruthy(stores: { ReadableStore<any> }): ReadableStore<boolean>
	local storeArray = Validation.EnsureStoreArrayIsValid("Store.AnyTruthy", stores)

	return Store.Derive(function(): boolean
		for _, storeHandle in storeArray do
			if Records.GetRequiredStoreRecord(storeHandle, "Store.AnyTruthy: dependency destroyed").Value then
				return true
			end
		end

		return false
	end, storeArray :: { ReadableStore<any> })
end

function Store.Match(sourceStore: ReadableStore<any>, cases: { [any]: ReadableStore<any> }): ReadableStore<any>
	Validation.EnsureValueIsLiveStore(sourceStore, "Store.Match: source must be a live Store")

	if type(cases) ~= "table" then
		ErrorHandler.RaiseUsageError("Store.Match: cases must be a table")
	end

	local caseStoresByKey = {}
	local dependencies = { sourceStore :: ReadableStore<any> }

	for key, caseStore in cases do
		Validation.EnsureValueIsLiveStore(caseStore, `Store.Match: case '{tostring(key)}' is not a live Store`)
		caseStoresByKey[key] = caseStore
		table.insert(dependencies, caseStore :: ReadableStore<any>)
	end

	local initialKey = Records.GetRequiredStoreRecord(sourceStore, "Store.Match: source must be a live Store").Value
	local initialCaseStore = caseStoresByKey[initialKey] or caseStoresByKey["_"]

	if initialCaseStore == nil then
		ErrorHandler.RaiseUsageError("Store.Match: initial case not found and no default '_' case")
	end

	local lastResolvedValue: any = nil
	local hasResolvedAtLeastOnce = false

	return Store.Derive(function(): any
		local sourceKey = Records.GetRequiredStoreRecord(sourceStore, "Store.Match: source must be a live Store").Value
		local caseStore = caseStoresByKey[sourceKey] or caseStoresByKey["_"]

		if caseStore == nil then
			ErrorHandler.Report({
				Module = "Store",
				Phase = "Match",
				Message = `No case exists for key '{tostring(sourceKey)}'`,
				Error = ErrorHandler.NoError,
			})

			if hasResolvedAtLeastOnce then
				return lastResolvedValue
			end

			ErrorHandler.RaiseUsageError("Store.Match: no case found")
		end

		lastResolvedValue = Records.GetRequiredStoreRecord(caseStore, "Store.Match: case store was destroyed").Value
		hasResolvedAtLeastOnce = true

		return lastResolvedValue
	end, dependencies)
end

function Store.Readonly<Value>(store: ReadableStore<Value>): ReadableStore<Value>
	local sourceRecord = Validation.EnsureValueIsLiveStore(store, "Store.Readonly: store must be a live Store")
	local storeHandle = Records.CreateStoreHandle("readonly", storeMeta)
	local storeRecord = Records.GetRequiredStoreRecord(storeHandle, "Store.Readonly: failed to create store")

	storeRecord.Value = sourceRecord.Value
	storeRecord.Compute = function(): any
		return Records.GetRequiredStoreRecord(store, "Store.Readonly: source store destroyed").Value
	end
	storeRecord.Dependencies = { store :: any }

	Records.AppendToDerivedConsumers(sourceRecord, storeHandle)

	return storeHandle :: ReadableStore<Value>
end

function Store.IsStore(value: unknown): boolean
	return Records.ValueIsLiveStoreHandle(value)
end

function Store.Batch(block: () -> ()): ()
	if type(block) ~= "function" then
		ErrorHandler.RaiseUsageError("Store.Batch: block must be a function")
	end

	Notifications.EnterBatch()

	local blockSucceeded, blockError = pcall(function() block() end)

	Notifications.LeaveBatchAndFlushIfOutermost()

	if not blockSucceeded then
		ErrorHandler.Report({
			Module = "Store",
			Phase = "Batch",
			Error = blockError,
		})
	end
end

function Store.Transaction(block: () -> ()): ()
	if type(block) ~= "function" then
		ErrorHandler.RaiseUsageError("Store.Transaction: block must be a function")
	end

	Notifications.EnterTransaction()

	local blockSucceeded, blockError = pcall(function() block() end)

	Notifications.LeaveTransactionAndScheduleFlushIfOutermost()

	if not blockSucceeded then
		ErrorHandler.Report({
			Module = "Store",
			Phase = "Transaction",
			Error = blockError,
		})
	end
end

function Store.Snapshot(...: ReadableStore<any>): Snapshot
	local snapshot: Snapshot = {}

	for _, store in { ... } do
		local storeRecord = Validation.EnsureValueIsLiveStore(store, "Store.Snapshot: all arguments must be live Stores")

		if storeRecord.Name ~= nil then
			snapshot[storeRecord.Name] = storeRecord.Value
		else
			snapshot[store :: any] = storeRecord.Value
		end
	end

	return snapshot
end

function Store.Restore(snapshot: Snapshot, options: RestoreOptions?): ()
	if type(snapshot) ~= "table" then
		ErrorHandler.RaiseUsageError("Store.Restore: snapshot must be a table")
	end

	local strict = Validation.GetValidatedRestoreStrictOption(options)

	Store.Transaction(function()
		for key, value in snapshot do
			if type(key) ~= "string" then
				if strict then
					ErrorHandler.RaiseUsageError("Store.Restore: snapshot contains unnamed store entry which is not restorable")
				end

				continue
			end

			local storeHandle = Records.GetNamedStore(key)

			if storeHandle == nil then
				if strict then
					ErrorHandler.RaiseUsageError(`Store.Restore: unknown store '{key}'`)
				end

				continue
			end

			local storeRecord = Records.GetStoreRecord(storeHandle)

			if storeRecord == nil or storeRecord.Destroyed then
				if strict then
					ErrorHandler.RaiseUsageError(`Store.Restore: store '{key}' is destroyed`)
				end
			elseif storeRecord.Kind ~= "value" then
				if strict then
					ErrorHandler.RaiseUsageError(`Store.Restore: store '{key}' is not writable`)
				end
			else
				storeHandle:Set(value)
			end
		end
	end)
end

function Store.History<Value>(store: WritableStore<Value>, limit: number?): History<Value>
	local storeRecord = Validation.EnsureValueIsLiveStore(store, "Store.History: store must be a writable live Store")

	if storeRecord.Kind ~= "value" then
		ErrorHandler.RaiseUsageError("Store.History: store must be a writable live Store")
	end

	local undoLimit = if limit == nil then 100 else Validation.EnsurePositiveInteger(
		limit,
		"Store.History: limit must be a positive integer or nil"
	)

	type HistoryEntry = { Value: Value }

	local undoStack: { HistoryEntry } = {}
	local redoStack: { HistoryEntry } = {}
	local canUndo = Store.Value(false)
	local canRedo = Store.Value(false)
	local applyingHistoryChange = false
	local historyIsDestroyed = false

	local function updateHistoryAvailabilityStores(): ()
		canUndo:Set(#undoStack > 0)
		canRedo:Set(#redoStack > 0)
	end

	local subscription = store:Subscribe(function(_newValue: Value, oldValue: Value?): ()
		if applyingHistoryChange then
			return
		end

		table.insert(undoStack, {
			Value = oldValue :: Value,
		})

		while #undoStack > undoLimit do
			table.remove(undoStack, 1)
		end

		table.clear(redoStack)
		updateHistoryAvailabilityStores()
	end, {
		Immediate = false,
	})

	return {
		CanUndo = canUndo :: ReadableStore<boolean>,
		CanRedo = canRedo :: ReadableStore<boolean>,

		Undo = function(): boolean
			if historyIsDestroyed or #undoStack == 0 then
				return false
			end

			local undoEntry = table.remove(undoStack, #undoStack) :: HistoryEntry
			local currentStoreRecord = Records.GetRequiredStoreRecord(store, "Store.History: store is destroyed")

			table.insert(redoStack, {
				Value = currentStoreRecord.Value :: Value,
			})

			applyingHistoryChange = true
			store:Set(undoEntry.Value)
			applyingHistoryChange = false

			updateHistoryAvailabilityStores()
			return true
		end,

		Redo = function(): boolean
			if historyIsDestroyed or #redoStack == 0 then
				return false
			end

			local redoEntry = table.remove(redoStack, #redoStack) :: HistoryEntry
			local currentStoreRecord = Records.GetRequiredStoreRecord(store, "Store.History: store is destroyed")

			table.insert(undoStack, {
				Value = currentStoreRecord.Value :: Value,
			})

			applyingHistoryChange = true
			store:Set(redoEntry.Value)
			applyingHistoryChange = false

			updateHistoryAvailabilityStores()
			return true
		end,

		Clear = function(): ()
			table.clear(undoStack)
			table.clear(redoStack)
			updateHistoryAvailabilityStores()
		end,

		Destroy = function(): ()
			if historyIsDestroyed then
				return
			end

			historyIsDestroyed = true
			subscription:Disconnect()
			canUndo:Destroy()
			canRedo:Destroy()
		end,
	}
end


return table.freeze(Store)

