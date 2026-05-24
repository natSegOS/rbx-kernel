--!strict

local Records = {}

local ErrorHandler = require(script.Parent.Parent.ErrorHandler)
local Types = require(script.Parent._Types)

type StoreKind = Types.StoreKind
type StoreRecord = Types.StoreRecord
type SubscriberRecord = Types.SubscriberRecord
type WaiterRecord = Types.WaiterRecord

local storeRecordsByHandle: { [any]: StoreRecord } = setmetatable({}, { __mode = "k" }) :: any
local namedStoresByName: { [string]: any } = {}


function Records.CreateStoreHandle(storeKind: StoreKind, storeMeta: { [string]: any }): any
	local storeHandle = setmetatable({}, storeMeta)

	storeRecordsByHandle[storeHandle] = {
		Destroyed = false,
		Kind = storeKind,
		Value = nil,
		Dirty = false,
		DirtyOldValue = nil,
		Subscribers = nil,
		Waiters = nil,
		ChangedSignal = nil,
		Name = nil,
		Equals = nil,
		Compute = nil,
		Dependencies = nil,
		DerivedConsumers = nil,
	}

	return storeHandle
end

function Records.ValueIsLiveStoreHandle(value: unknown): boolean
	return type(value) == "table" and storeRecordsByHandle[value :: any] ~= nil
end

function Records.GetStoreRecord(storeHandle: any): StoreRecord?
	return storeRecordsByHandle[storeHandle]
end

function Records.GetRequiredStoreRecord(storeHandle: any, usageErrorMessage: string): StoreRecord
	local storeRecord = storeRecordsByHandle[storeHandle]

	if storeRecord == nil or storeRecord.Destroyed then
		ErrorHandler.RaiseUsageError(usageErrorMessage)
	end

	return storeRecord
end

function Records.RegisterNamedStore(name: string, storeHandle: any): ()
	namedStoresByName[name] = storeHandle
end

function Records.ForgetNamedStoreIfStillRegistered(name: string, storeHandle: any): ()
	if namedStoresByName[name] == storeHandle then
		namedStoresByName[name] = nil
	end
end

function Records.GetNamedStore(name: string): any?
	return namedStoresByName[name]
end

function Records.NameIsAlreadyRegistered(name: string): boolean
	return namedStoresByName[name] ~= nil
end


-- ── Lazy-append helpers ───────────────────────────────────────────────────────

function Records.AppendToSubscribers(storeRecord: StoreRecord, entry: SubscriberRecord): ()
	local subscribers = storeRecord.Subscribers :: {SubscriberRecord}

	if subscribers == nil then
		subscribers = {}
		storeRecord.Subscribers = subscribers
	end

	table.insert(subscribers, entry)
end

function Records.AppendToWaiters(storeRecord: StoreRecord, entry: WaiterRecord): ()
	local waiters = storeRecord.Waiters :: {WaiterRecord}

	if waiters == nil then
		waiters = {}
		storeRecord.Waiters = waiters
	end

	table.insert(waiters, entry)
end

function Records.AppendToDerivedConsumers(storeRecord: StoreRecord, consumerHandle: unknown): ()
	local consumers = storeRecord.DerivedConsumers :: {unknown}

	if consumers == nil then
		consumers = {}
		storeRecord.DerivedConsumers = consumers
	end

	table.insert(consumers, consumerHandle)
end


function Records.DetachDerivedConsumerFromDependency(dependencyStoreHandle: unknown, consumerStoreHandle: unknown): ()
	local dependencyRecord = Records.GetStoreRecord(dependencyStoreHandle)

	if dependencyRecord == nil then
		return
	end

	local consumers = dependencyRecord.DerivedConsumers

	if consumers == nil then
		return
	end

	for index, derivedConsumer in consumers do
		if derivedConsumer == consumerStoreHandle then
			table.remove(consumers, index)
			return
		end
	end
end

return Records

