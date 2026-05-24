--!strict

local Connection = require(script.Parent.Connection)
local Context = require(script.Parent.Context)
local ErrorHandler = require(script.Parent.ErrorHandler)
local Rule = require(script.Parent.Rule)
local Scheduler = require(script.Parent.Scheduler)
local Signal = require(script.Parent.Signal)
local Store = require(script.Parent.Store)
local Task = require(script.Parent.Task)

local PathComputation = require(script._PathComputation)
local PolicyHelpers = require(script._Policy)
local Records = require(script._Records)
local Types = require(script._Types)

export type ExitOrdering = Types.ExitOrdering
export type Deferral = Types.Deferral
export type ExitOrderingSet = Types.ExitOrderingSet
export type DeferralSet = Types.DeferralSet
export type TransitionEvent = Types.TransitionEvent
export type TransitionFrame = Types.TransitionFrame
export type UpdateFrame = Types.UpdateFrame
export type SwitchOptions = Types.SwitchOptions
export type SnapshotOptions = Types.SnapshotOptions
export type Snapshot = Types.Snapshot
export type GuardOptions = Types.GuardOptions
export type FSMTraceEvent = Types.FSMTraceEvent
export type Policy = Types.Policy
export type PartialPolicy = Types.PartialPolicy
export type FSM<ContextValue> = Types.FSM<ContextValue>
export type Mode<ContextValue> = Types.Mode<ContextValue>
export type FSMModuleType = Types.FSMModuleType

type FSMRecord = Records.FSMRecord
type ModeRecord = Records.ModeRecord

-- ── Tracer ────────────────────────────────────────────────────────────────────

local activeTracer: ((Types.FSMTraceEvent) -> ())? = nil

local function emitTrace(event: string, fsmRecord: FSMRecord, extra: { [string]: any }?): ()
	if activeTracer == nil then return end
	local fn = activeTracer :: (Types.FSMTraceEvent) -> ()
	local payload: { [string]: any } = { Event = event, Tag = fsmRecord.Policy.Tag }
	if extra ~= nil then
		for k, v in extra do
			payload[k] = v
		end
	end
	ErrorHandler.Protect(function()
		fn(payload :: Types.FSMTraceEvent)
	end, "FSM", "Trace")
end

-- ── Error policy ──────────────────────────────────────────────────────────────

local function handleFSMError(fsmRecord: FSMRecord, phase: string, err: unknown): ()
	ErrorHandler.Report({ Module = "FSM", Phase = phase, Error = err }, fsmRecord.Policy.ErrorPolicy)
end

-- ── IsActiveStore helpers ─────────────────────────────────────────────────────

local function getOrCreateIsActiveStore(fsmRecord: FSMRecord, name: string): any
	local entry = fsmRecord._isActiveStores[name]
	if entry ~= nil then
		return entry.readonly
	end
	local isActive = false
	for _, m in fsmRecord.ActivePath do
		if m == name then
			isActive = true
			break
		end
	end
	local writable = Store.Value(isActive)
	local readonly = Store.Readonly(writable)
	fsmRecord._isActiveStores[name] = { writable = writable, readonly = readonly }
	return readonly
end

local function updateIsActiveStores(fsmRecord: FSMRecord, fromPath: { string }, toPath: { string }): ()
	local fromSet: { [string]: boolean } = {}
	for _, m in fromPath do
		fromSet[m] = true
	end
	local toSet: { [string]: boolean } = {}
	for _, m in toPath do
		toSet[m] = true
	end
	for name, entry in fsmRecord._isActiveStores do
		local wasActive = fromSet[name] == true
		local isActive = toSet[name] == true
		if wasActive ~= isActive then
			entry.writable:Set(isActive)
		end
	end
end

-- ── Mode exit ─────────────────────────────────────────────────────────────────

local function exitMode(fsmRecord: FSMRecord, modeHandle: any, frame: TransitionFrame): ()
	local modeRecord = Records.GetModeRecord(modeHandle)
	if modeRecord == nil or modeRecord.ActiveCtx == nil then return end

	local ctx = modeRecord.ActiveCtx

	for _, conn in modeRecord.UpdateConns do
		conn:Disconnect()
	end
	table.clear(modeRecord.UpdateConns)

	for _, conn in modeRecord.GuardConns do
		conn:Disconnect()
	end
	table.clear(modeRecord.GuardConns)

	for _, fn in modeRecord.OnExitFns do
		local ok, result = pcall(fn, ctx, frame)
		if not ok then
			handleFSMError(fsmRecord, "Exit", result)
		else
			if type(result) == "function" then
				ErrorHandler.Protect(result :: () -> (), "FSM", "ExitDisposer")
			elseif Task.IsTask(result) then
				ErrorHandler.Report({
					Module = "FSM",
					Phase = "ExitTaskIgnored",
					Error = "OnExit returned a Task; async exit is not supported",
				})
			end
		end
	end

	for _, d in modeRecord.ActiveDisposers do
		ErrorHandler.Protect(d, "FSM", "ExitDisposer")
	end
	table.clear(modeRecord.ActiveDisposers)

	for _, ruleHandle in modeRecord.AttachedRules do
		if Rule.IsRule(ruleHandle) then
			(ruleHandle :: any):Disable()
		end
	end

	if fsmRecord.Policy.CancelTasksOnExit and modeRecord.TaskGroupHandle ~= nil then
		modeRecord.TaskGroupHandle:CancelAll(Task.Reason.ModeExit)
	end

	if Context.IsContext(ctx) then
		ctx:Destroy()
	end
	modeRecord.ActiveCtx = nil
	modeRecord.ActiveStartedAt = nil
end

-- ── FSMMethods declared early so enterMode can reference FSMMethods.Switch ───

local FSMMethods = {}

local fsmMeta = table.freeze({
	__metatable = "FSM",
	__index = function(self: any, key: string): any
		if key == "ActiveStore" then
			local rec = Records.GetFSMRecord(self)
			return if rec ~= nil then rec.ActiveStore else nil
		elseif key == "TransitionSignal" then
			local rec = Records.GetFSMRecord(self)
			return if rec ~= nil then rec.TransitionSignal else nil
		end
		return FSMMethods[key]
	end,
	__newindex = function(_, k: string)
		ErrorHandler.RaiseUsageError(`FSM: '{k}' is read-only`)
	end,
})

-- ── Mode enter ────────────────────────────────────────────────────────────────

local function enterMode(fsmHandle: any, fsmRecord: FSMRecord, modeHandle: any, frame: TransitionFrame): ()
	local modeRecord = Records.GetModeRecord(modeHandle)
	if modeRecord == nil or modeRecord.Destroyed then return end

	local startedAt = Scheduler.Now()
	modeRecord.ActiveStartedAt = startedAt

	local providerValues: { [any]: any } = {}
	local providerCleanups: { () -> () } = {}

	for _, provider in modeRecord.Providers do
		if type(provider) == "function" then
			local ok, values, cleanup = pcall(provider, fsmRecord.CtxHandle, frame)
			if ok then
				if type(values) == "table" then
					for k, v in values do
						providerValues[k] = v
					end
				end
				if type(cleanup) == "function" then
					table.insert(providerCleanups, cleanup :: () -> ())
				end
			else
				handleFSMError(fsmRecord, "Provide", values)
			end
		elseif type(provider) == "table" then
			for k, v in provider do
				providerValues[k] = v
			end
		end
	end

	local modeCtx = fsmRecord.CtxHandle:Layer(
		providerValues,
		if #providerCleanups > 0
			then function()
				for _, c in providerCleanups do
					ErrorHandler.Protect(c, "FSM", "ProvideCleanup")
				end
			end
			else nil
	)
	modeRecord.ActiveCtx = modeCtx

	for _, fn in modeRecord.OnEnterFns do
		local ok, result = pcall(fn, modeCtx, frame)
		if not ok then
			handleFSMError(fsmRecord, "Enter", result)
		else
			if type(result) == "function" then
				table.insert(modeRecord.ActiveDisposers, result :: () -> ())
			elseif Task.IsTask(result) then
				if modeRecord.TaskGroupHandle == nil then
					modeRecord.TaskGroupHandle = Task.Group()
				end
				(modeRecord.TaskGroupHandle :: any):Add(result)
			end
		end
	end

	for _, factory in modeRecord.AddedFactories do
		local ok, result = ErrorHandler.Protect(function()
			return factory(modeCtx, frame)
		end, "FSM", "Factory")
		if ok then
			if type(result) == "function" then
				table.insert(modeRecord.ActiveDisposers, result :: () -> ())
			elseif Task.IsTask(result) then
				if modeRecord.TaskGroupHandle == nil then
					modeRecord.TaskGroupHandle = Task.Group()
				end
				(modeRecord.TaskGroupHandle :: any):Add(result)
			end
		end
	end

	for _, ruleHandle in modeRecord.AttachedRules do
		if Rule.IsRule(ruleHandle) then
			(ruleHandle :: any):Enable(modeCtx)
		end
	end

	for _, updateFn in modeRecord.OnUpdateFns do
		local fn = updateFn
		local updateFrame: Types.UpdateFrame = { Mode = modeRecord.RegistryName, StartedAt = startedAt }
		local ok, conn = ErrorHandler.Protect(function()
			return Scheduler.OnStep(function(dt: number)
				if modeRecord.ActiveCtx == nil then return end
				ErrorHandler.Protect(function()
					fn(modeCtx, dt, updateFrame)
				end, "FSM", "Update")
			end)
		end, "FSM", "Update")
		if ok then
			table.insert(modeRecord.UpdateConns, conn :: Connection.Connection)
		end
	end

	local fnGuards: { Records.GuardEntry } = {}
	for _, g in modeRecord.Guards do
		if Store.IsStore(g.GuardValue) then
			local guardEntry = g
			local conn = (g.GuardValue :: any):Subscribe(function(value: any)
				if value == true and modeRecord.ActiveCtx ~= nil then
					FSMMethods.Switch(fsmHandle, guardEntry.To, {
						Reason = guardEntry.Reason,
						Data = guardEntry.Data,
						Immediate = not guardEntry.Defer,
					})
				end
			end, { Immediate = false })
			table.insert(modeRecord.GuardConns, conn)
		else
			table.insert(fnGuards, g)
		end
	end

	table.sort(fnGuards, function(a: Records.GuardEntry, b: Records.GuardEntry): boolean
		if a.Priority ~= b.Priority then
			return a.Priority > b.Priority
		end
		return a.InsertIdx < b.InsertIdx
	end)

	for _, g in fnGuards do
		local ok, result = ErrorHandler.Protect(function()
			return g.GuardValue(modeCtx, frame)
		end, "FSM", "Guard")
		if ok and result == true then
			local guardEntry = g
			if guardEntry.Defer then
				Scheduler.Defer(function()
					if modeRecord.ActiveCtx ~= nil then
						FSMMethods.Switch(fsmHandle, guardEntry.To, {
							Reason = guardEntry.Reason,
							Data = guardEntry.Data,
						})
					end
				end)
			else
				FSMMethods.Switch(fsmHandle, guardEntry.To, {
					Reason = guardEntry.Reason,
					Data = guardEntry.Data,
					Immediate = true,
				})
			end
			break
		end
	end
end

-- ── Transition execution ──────────────────────────────────────────────────────

local function drainSwitchQueue(fsmHandle: any, fsmRecord: FSMRecord): ()
	while #fsmRecord.SwitchQueue > 0 and not fsmRecord.Destroyed and not fsmRecord.Disposing do
		local req = table.remove(fsmRecord.SwitchQueue, 1) :: { name: string, opts: SwitchOptions? }
		local currentLeaf = fsmRecord.ActivePath[#fsmRecord.ActivePath] or ""
		if req.name ~= currentLeaf and fsmRecord.Modes[req.name] ~= nil then
			FSMMethods.Switch(fsmHandle, req.name, req.opts)
			if fsmRecord.Transitioning then break end
		end
	end
end

local function executeTransition(fsmHandle: any, fsmRecord: FSMRecord, targetName: string, opts: SwitchOptions?): ()
	if fsmRecord.Transitioning then
		if fsmRecord.Policy.Deferral == "Queue" then
			table.insert(fsmRecord.SwitchQueue, { name = targetName, opts = opts })
		end
		return
	end

	fsmRecord.Transitioning = true

	-- compute paths → find LCA → build frame
	local fromPath = fsmRecord.ActivePath
	local toPath = PathComputation.ComputePath(fsmRecord, targetName)
	local lcaIdx = PathComputation.FindLCA(fromPath, toPath)

	local frame: TransitionFrame = {
		From = fromPath[#fromPath] or "",
		To = targetName,
		Reason = opts and opts.Reason or nil,
		Data = opts and opts.Data or nil,
		StartedAt = Scheduler.Now(),
		Immediate = if opts ~= nil then opts.Immediate == true else false,
	}

	-- exit below LCA (leaf-first by default)
	local exitModes: { string } = {}
	for i = #fromPath, lcaIdx + 1, -1 do
		table.insert(exitModes, fromPath[i])
	end
	if fsmRecord.Policy.ExitOrdering == "ParentFirst" then
		local rev: { string } = {}
		for i = #exitModes, 1, -1 do
			table.insert(rev, exitModes[i])
		end
		exitModes = rev
	end

	for _, modeName in exitModes do
		local modeHandle = fsmRecord.Modes[modeName]
		if modeHandle ~= nil then
			exitMode(fsmRecord, modeHandle, frame)
		end
	end

	-- update history for exited modes
	for _, modeName in exitModes do
		local modeHandle = fsmRecord.Modes[modeName]
		if modeHandle ~= nil then
			local modeRecord = Records.GetModeRecord(modeHandle)
			if modeRecord ~= nil then
				local parentName = PathComputation.GetModeParentName(fsmRecord, modeRecord)
				if parentName ~= nil then
					fsmRecord.HistoryMap[parentName] = modeName
				end
			end
		end
	end

	-- set active path and stores
	local prevPath = fsmRecord.ActivePath
	fsmRecord.ActivePath = toPath
	fsmRecord._activeStoreWritable:Set(targetName)
	updateIsActiveStores(fsmRecord, prevPath, toPath)

	-- enter below LCA (parent-to-leaf)
	for i = lcaIdx + 1, #toPath do
		local modeName = toPath[i]
		local modeHandle = fsmRecord.Modes[modeName]
		if modeHandle ~= nil then
			enterMode(fsmHandle, fsmRecord, modeHandle, frame)
		end
	end

	-- fire TransitionSignal and unmark
	local event: Types.TransitionEvent = {
		From = frame.From,
		To = frame.To,
		Reason = frame.Reason,
		Data = frame.Data,
	}
	fsmRecord.TransitionSignal:Fire(event)
	emitTrace("FSM.Transition", fsmRecord, { From = frame.From, To = frame.To })

	fsmRecord.Transitioning = false
	drainSwitchQueue(fsmHandle, fsmRecord)
end

-- ── FSM instance methods ──────────────────────────────────────────────────────

local ModeMethods = {}

local modeMeta = table.freeze({
	__metatable = "FSMMode",
	__index = ModeMethods,
	__newindex = function(_, k: string)
		ErrorHandler.RaiseUsageError(`Mode: '{k}' is read-only`)
	end,
})

function FSMMethods:Context(): any
	local rec = Records.GetFSMRecord(self)
	if rec == nil or rec.Destroyed then
		ErrorHandler.RaiseUsageError("FSM.Context: FSM is destroyed")
	end
	return (rec :: FSMRecord).CtxHandle
end

function FSMMethods:Mode(name: string, builder: ((mode: any) -> ())?): any
	local rec = Records.GetFSMRecord(self)
	if rec == nil or rec.Destroyed then
		ErrorHandler.RaiseUsageError("FSM.Mode: FSM is destroyed")
	end
	if type(name) ~= "string" or #name == 0 then
		ErrorHandler.RaiseUsageError("FSM.Mode: name must be a non-empty string")
	end
	if builder ~= nil and type(builder) ~= "function" then
		ErrorHandler.RaiseUsageError("FSM.Mode: builder must be a function or nil")
	end

	local fsmRecord = rec :: FSMRecord
	local modeHandle = fsmRecord.Modes[name]
	if modeHandle == nil then
		local modeRecord: ModeRecord = {
			Destroyed = false,
			FSMHandle = self,
			RegistryName = name,
			Label = nil,
			ParentHandle = nil,
			OnEnterFns = {},
			OnExitFns = {},
			OnUpdateFns = {},
			Providers = {},
			Guards = {},
			GuardInsertCount = 0,
			AttachedRules = {},
			AttachedRuleSet = {},
			AddedFactories = {},
			TaskGroupHandle = nil,
			ActiveCtx = nil,
			ActiveDisposers = {},
			UpdateConns = {},
			GuardConns = {},
			ActiveStartedAt = nil,
		}
		modeHandle = Records.CreateModeHandle(modeRecord, modeMeta)
		fsmRecord.Modes[name] = modeHandle
	end

	if builder ~= nil then
		builder(modeHandle)
	end
	return modeHandle
end

function FSMMethods:HasMode(name: string): boolean
	local rec = Records.GetFSMRecord(self)
	if rec == nil then return false end
	if type(name) ~= "string" or #name == 0 then
		ErrorHandler.RaiseUsageError("FSM.HasMode: name must be a non-empty string")
	end
	return (rec :: FSMRecord).Modes[name] ~= nil
end

function FSMMethods:GetMode(name: string): any
	local rec = Records.GetFSMRecord(self)
	if rec == nil then return nil end
	if type(name) ~= "string" or #name == 0 then
		ErrorHandler.RaiseUsageError("FSM.GetMode: name must be a non-empty string")
	end
	return (rec :: FSMRecord).Modes[name]
end

function FSMMethods:Start(name: string): ()
	local rec = Records.GetFSMRecord(self)
	if rec == nil or rec.Destroyed then
		ErrorHandler.RaiseUsageError("FSM.Start: FSM is destroyed")
	end
	if (rec :: FSMRecord).Started then
		ErrorHandler.RaiseUsageError("FSM.Start: already started")
	end
	if type(name) ~= "string" or #name == 0 then
		ErrorHandler.RaiseUsageError("FSM.Start: name must be a non-empty string")
	end

	local fsmRecord = rec :: FSMRecord

	if fsmRecord.Modes[name] == nil then
		ErrorHandler.RaiseUsageError("FSM.Start: mode '" .. name .. "' not registered")
	end

	for modeName, modeHandle in fsmRecord.Modes do
		local modeRecord = Records.GetModeRecord(modeHandle)
		if modeRecord ~= nil then
			for _, guardEntry in modeRecord.Guards do
				if fsmRecord.Modes[guardEntry.To] == nil then
					ErrorHandler.RaiseUsageError(
						`FSM.Start: guard in mode '{modeName}' targets unregistered mode '{guardEntry.To}'`
					)
				end
			end
		end
	end

	fsmRecord.Started = true

	local toPath = PathComputation.ComputePath(fsmRecord, name)
	local prevPath: { string } = {}

	local frame: TransitionFrame = {
		From = "",
		To = name,
		Reason = "Start",
		Data = nil,
		StartedAt = Scheduler.Now(),
		Immediate = true,
	}

	fsmRecord.ActivePath = toPath
	fsmRecord._activeStoreWritable:Set(name)
	updateIsActiveStores(fsmRecord, prevPath, toPath)

	for i = 1, #toPath do
		local modeName = toPath[i]
		local modeHandle = fsmRecord.Modes[modeName]
		if modeHandle ~= nil then
			enterMode(self, fsmRecord, modeHandle, frame)
		end
	end

	local event: Types.TransitionEvent = { From = "", To = name, Reason = "Start", Data = nil }
	fsmRecord.TransitionSignal:Fire(event)
	emitTrace("FSM.Start", fsmRecord, { To = name })
end

function FSMMethods:Switch(name: string, opts: SwitchOptions?): ()
	local rec = Records.GetFSMRecord(self)
	if rec == nil or rec.Destroyed then
		ErrorHandler.RaiseUsageError("FSM.Switch: FSM is destroyed")
	end
	if not (rec :: FSMRecord).Started then
		ErrorHandler.RaiseUsageError("FSM.Switch: FSM has not started")
	end
	if (rec :: FSMRecord).Modes[name] == nil then
		ErrorHandler.RaiseUsageError("FSM.Switch: mode '" .. name .. "' not registered")
	end
	if opts ~= nil and type(opts) ~= "table" then
		ErrorHandler.RaiseUsageError("FSM.Switch: opts must be a table or nil")
	end

	local fsmRecord = rec :: FSMRecord
	local currentLeaf = fsmRecord.ActivePath[#fsmRecord.ActivePath] or ""
	if currentLeaf == name then return end
	if fsmRecord.Disposing then return end

	local immediate = opts ~= nil and opts.Immediate == true

	if fsmRecord.Transitioning then
		if fsmRecord.Policy.Deferral == "Queue" then
			table.insert(fsmRecord.SwitchQueue, { name = name, opts = opts })
		end
		return
	end

	if immediate then
		executeTransition(self, fsmRecord, name, opts)
		return
	end

	if fsmRecord.Policy.SingleSwitchPerFrame then
		fsmRecord.PendingSwitch = { name = name, opts = opts }
		if not fsmRecord.DeferScheduled then
			fsmRecord.DeferScheduled = true
			local fsmHandle = self
			Scheduler.Defer(function()
				fsmRecord.DeferScheduled = false
				local pending = fsmRecord.PendingSwitch
				fsmRecord.PendingSwitch = nil
				if pending ~= nil and not fsmRecord.Destroyed and not fsmRecord.Disposing and not fsmRecord.Transitioning then
					local leaf = fsmRecord.ActivePath[#fsmRecord.ActivePath] or ""
					if leaf ~= pending.name and fsmRecord.Modes[pending.name] ~= nil then
						executeTransition(fsmHandle, fsmRecord, pending.name, pending.opts)
					end
				end
			end)
		end
	else
		local fsmHandle = self
		Scheduler.Defer(function()
			if fsmRecord.Destroyed or fsmRecord.Disposing or fsmRecord.Transitioning then return end
			local leaf = fsmRecord.ActivePath[#fsmRecord.ActivePath] or ""
			if leaf ~= name and fsmRecord.Modes[name] ~= nil then
				executeTransition(fsmHandle, fsmRecord, name, opts)
			end
		end)
	end
end

function FSMMethods:CanSwitch(name: string): boolean
	local rec = Records.GetFSMRecord(self)
	if rec == nil or rec.Destroyed then return false end
	if not (rec :: FSMRecord).Started then return false end
	if (rec :: FSMRecord).Modes[name] == nil then return false end
	local currentLeaf = (rec :: FSMRecord).ActivePath[#(rec :: FSMRecord).ActivePath] or ""
	return currentLeaf ~= name
end

function FSMMethods:Current(): string
	local rec = Records.GetFSMRecord(self)
	if rec == nil then return "" end
	local fsmRecord = rec :: FSMRecord
	return fsmRecord.ActivePath[#fsmRecord.ActivePath] or ""
end

function FSMMethods:IsActive(name: string): boolean
	local rec = Records.GetFSMRecord(self)
	if rec == nil then return false end
	for _, m in (rec :: FSMRecord).ActivePath do
		if m == name then return true end
	end
	return false
end

function FSMMethods:InMode(name: string): boolean
	local rec = Records.GetFSMRecord(self)
	if rec == nil then return false end
	local fsmRecord = rec :: FSMRecord
	return (fsmRecord.ActivePath[#fsmRecord.ActivePath] or "") == name
end

function FSMMethods:Path(): { string }
	local rec = Records.GetFSMRecord(self)
	if rec == nil then return {} end
	return table.clone((rec :: FSMRecord).ActivePath)
end

function FSMMethods:History(parentName: string): string?
	local rec = Records.GetFSMRecord(self)
	if rec == nil then return nil end
	return (rec :: FSMRecord).HistoryMap[parentName]
end

function FSMMethods:SwitchToHistory(parentName: string, opts: SwitchOptions?): ()
	local rec = Records.GetFSMRecord(self)
	if rec == nil or rec.Destroyed then
		ErrorHandler.RaiseUsageError("FSM.SwitchToHistory: FSM is destroyed")
	end
	if not (rec :: FSMRecord).Started then
		ErrorHandler.RaiseUsageError("FSM.SwitchToHistory: FSM has not started")
	end
	local target = (rec :: FSMRecord).HistoryMap[parentName]
	if target == nil then return end
	FSMMethods.Switch(self, target, opts)
end

function FSMMethods:ClearHistory(parentName: string?): ()
	local rec = Records.GetFSMRecord(self)
	if rec == nil then return end
	if parentName ~= nil then
		(rec :: FSMRecord).HistoryMap[parentName] = nil
	else
		table.clear((rec :: FSMRecord).HistoryMap)
	end
end

function FSMMethods:Snapshot(_opts: Types.SnapshotOptions?): Types.Snapshot
	local rec = Records.GetFSMRecord(self)
	if rec == nil then
		return { ActivePath = {}, History = {} }
	end
	local fsmRecord = rec :: FSMRecord
	return {
		ActivePath = table.clone(fsmRecord.ActivePath),
		History = table.clone(fsmRecord.HistoryMap),
	}
end

function FSMMethods:Restore(snapshot: Types.Snapshot, opts: SwitchOptions?): ()
	local rec = Records.GetFSMRecord(self)
	if rec == nil or rec.Destroyed then
		ErrorHandler.RaiseUsageError("FSM.Restore: FSM is destroyed")
	end
	if not (rec :: FSMRecord).Started then
		ErrorHandler.RaiseUsageError("FSM.Restore: FSM has not started")
	end
	local fsmRecord = rec :: FSMRecord
	local leaf = snapshot.ActivePath[#snapshot.ActivePath]
	if leaf == nil then return end
	if fsmRecord.Modes[leaf] == nil then return end

	fsmRecord.HistoryMap = table.clone(snapshot.History)

	local mergedOpts: SwitchOptions = {
		Reason = "Restore",
		Data = snapshot,
		Immediate = opts ~= nil and opts.Immediate or nil,
	}
	FSMMethods.Switch(self, leaf, mergedOpts)
end

function FSMMethods:OnTransition(fn: (event: Types.TransitionEvent) -> ()): Connection.Connection
	local rec = Records.GetFSMRecord(self)
	if rec == nil then
		ErrorHandler.RaiseUsageError("FSM.OnTransition: invalid FSM handle")
	end
	return (rec :: FSMRecord).TransitionSignal:Connect(fn)
end

function FSMMethods:WaitForTransition(): Types.TransitionEvent
	local rec = Records.GetFSMRecord(self)
	if rec == nil or rec.Destroyed then
		ErrorHandler.RaiseUsageError("FSM.WaitForTransition: FSM is destroyed")
	end
	local ok, result = pcall(function()
		return (rec :: FSMRecord).TransitionSignal:Wait()
	end)
	if not ok then
		ErrorHandler.RaiseUsageError("FSM.WaitForTransition: FSM destroyed")
	end
	return result :: Types.TransitionEvent
end

function FSMMethods:Policy(opts: Types.PartialPolicy): any
	local rec = Records.GetFSMRecord(self)
	if rec == nil or rec.Destroyed then
		ErrorHandler.RaiseUsageError("FSM.Policy: FSM is destroyed")
	end
	if (rec :: FSMRecord).Started then
		ErrorHandler.RaiseUsageError("FSM.Policy: cannot change policy after start")
	end
	local ok, msg = PolicyHelpers.ValidatePolicy(opts)
	if not ok then
		ErrorHandler.RaiseUsageError("FSM.Policy: " .. (msg :: string))
	end
	local fsmRecord = rec :: FSMRecord
	for k, v in opts :: any do
		(fsmRecord.Policy :: any)[k] = v
	end
	return self
end

function FSMMethods:IsStarted(): boolean
	local rec = Records.GetFSMRecord(self)
	if rec == nil then return false end
	return (rec :: FSMRecord).Started
end

function FSMMethods:IsDestroyed(): boolean
	local rec = Records.GetFSMRecord(self)
	if rec == nil then return true end
	return (rec :: FSMRecord).Destroyed
end

function FSMMethods:IsActiveStore(name: string): Store.ReadableStore<boolean>
	local rec = Records.GetFSMRecord(self)
	if rec == nil then
		ErrorHandler.RaiseUsageError("FSM.IsActiveStore: invalid FSM handle")
	end
	if type(name) ~= "string" or #name == 0 then
		ErrorHandler.RaiseUsageError("FSM.IsActiveStore: name must be a non-empty string")
	end
	return getOrCreateIsActiveStore(rec :: FSMRecord, name) :: Store.ReadableStore<boolean>
end

function FSMMethods:Destroy(): ()
	local rec = Records.GetFSMRecord(self)
	if rec == nil or rec.Destroyed then return end
	if rec.Disposing then return end

	local fsmRecord = rec :: FSMRecord
	fsmRecord.Disposing = true
	emitTrace("FSM.Destroy", fsmRecord)

	local exitPath = table.clone(fsmRecord.ActivePath)
	local exitFrame: TransitionFrame = {
		From = exitPath[#exitPath] or "",
		To = "",
		Reason = "Destroy",
		Data = nil,
		StartedAt = Scheduler.Now(),
		Immediate = true,
	}

	for i = #exitPath, 1, -1 do
		local modeName = exitPath[i]
		local modeHandle = fsmRecord.Modes[modeName]
		if modeHandle ~= nil then
			exitMode(fsmRecord, modeHandle, exitFrame)
		end
	end

	fsmRecord.ActivePath = {}
	fsmRecord._activeStoreWritable:Set("")
	updateIsActiveStores(fsmRecord, exitPath, {})

	for _, modeHandle in fsmRecord.Modes do
		local modeRecord = Records.GetModeRecord(modeHandle)
		if modeRecord ~= nil then
			modeRecord.Destroyed = true
			if modeRecord.TaskGroupHandle ~= nil then
				modeRecord.TaskGroupHandle:Destroy(Task.Reason.Shutdown)
			end
		end
	end

	fsmRecord.TransitionSignal:Destroy()

	for _, entry in fsmRecord._isActiveStores do
		entry.writable:Destroy()
	end
	fsmRecord._activeStoreWritable:Destroy()

	fsmRecord.Disposing = false
	fsmRecord.Destroyed = true
end

-- ── Mode instance methods ─────────────────────────────────────────────────────

function ModeMethods:Name(): string
	local rec = Records.GetModeRecord(self)
	if rec == nil then
		ErrorHandler.RaiseUsageError("Mode.Name: invalid mode handle")
	end
	return (rec :: ModeRecord).RegistryName
end

function ModeMethods:Parent(): any
	local rec = Records.GetModeRecord(self)
	if rec == nil then return nil end
	return (rec :: ModeRecord).ParentHandle
end

function ModeMethods:OnEnter(fn: any): any
	local rec = Records.GetModeRecord(self)
	if rec == nil or rec.Destroyed then
		ErrorHandler.RaiseUsageError("Mode.OnEnter: mode is destroyed")
	end
	if type(fn) ~= "function" then
		ErrorHandler.RaiseUsageError("Mode.OnEnter: fn must be a function")
	end
	table.insert((rec :: ModeRecord).OnEnterFns, fn)
	return self
end

function ModeMethods:OnExit(fn: any): any
	local rec = Records.GetModeRecord(self)
	if rec == nil or rec.Destroyed then
		ErrorHandler.RaiseUsageError("Mode.OnExit: mode is destroyed")
	end
	if type(fn) ~= "function" then
		ErrorHandler.RaiseUsageError("Mode.OnExit: fn must be a function")
	end
	table.insert((rec :: ModeRecord).OnExitFns, fn)
	return self
end

function ModeMethods:OnUpdate(fn: any): any
	local rec = Records.GetModeRecord(self)
	if rec == nil or rec.Destroyed then
		ErrorHandler.RaiseUsageError("Mode.OnUpdate: mode is destroyed")
	end
	if type(fn) ~= "function" then
		ErrorHandler.RaiseUsageError("Mode.OnUpdate: fn must be a function")
	end
	table.insert((rec :: ModeRecord).OnUpdateFns, fn)
	return self
end

function ModeMethods:Add(resource: any): any
	local rec = Records.GetModeRecord(self)
	if rec == nil or rec.Destroyed then
		ErrorHandler.RaiseUsageError("Mode.Add: mode is destroyed")
	end

	local modeRecord = rec :: ModeRecord

	if Rule.IsRule(resource) then
		if modeRecord.AttachedRuleSet[resource] then
			ErrorHandler.RaiseUsageError("Mode.Add: duplicate rule")
		end
		modeRecord.AttachedRuleSet[resource] = true
		table.insert(modeRecord.AttachedRules, resource)
		if modeRecord.ActiveCtx ~= nil then
			resource:Enable(modeRecord.ActiveCtx)
		end
	elseif Task.IsTask(resource) then
		if modeRecord.TaskGroupHandle == nil then
			modeRecord.TaskGroupHandle = Task.Group()
		end
		(modeRecord.TaskGroupHandle :: any):Add(resource)
	elseif Records.ValueIsModeHandle(resource) then
		local childRec = Records.GetModeRecord(resource)
		if childRec == nil then
			ErrorHandler.RaiseUsageError("Mode.Add: invalid mode handle")
		end
		local fsmRecord = Records.GetFSMRecord(modeRecord.FSMHandle)
		local childFSMRec = Records.GetFSMRecord((childRec :: ModeRecord).FSMHandle)
		if fsmRecord ~= childFSMRec then
			ErrorHandler.RaiseUsageError("Mode.Add: child mode must belong to the same FSM")
		end
		if (childRec :: ModeRecord).ParentHandle ~= nil then
			ErrorHandler.RaiseUsageError("Mode.Add: mode already has a parent (re-parenting is not allowed)")
		end
		if PathComputation.HasCycle(self, resource) then
			ErrorHandler.RaiseUsageError("Mode.Add: cycle detected in parent hierarchy")
		end
		(childRec :: ModeRecord).ParentHandle = self
	elseif type(resource) == "function" then
		table.insert(modeRecord.AddedFactories, resource)
		if modeRecord.ActiveCtx ~= nil then
			local fakeFrame: TransitionFrame = {
				From = modeRecord.RegistryName,
				To = modeRecord.RegistryName,
				Reason = "Add",
				Data = nil,
				StartedAt = modeRecord.ActiveStartedAt or Scheduler.Now(),
				Immediate = true,
			}
			local ok, result = ErrorHandler.Protect(function()
				return resource(modeRecord.ActiveCtx, fakeFrame)
			end, "FSM", "Factory")
			if ok then
				if type(result) == "function" then
					table.insert(modeRecord.ActiveDisposers, result :: () -> ())
				elseif Task.IsTask(result) then
					if modeRecord.TaskGroupHandle == nil then
						modeRecord.TaskGroupHandle = Task.Group()
					end
					(modeRecord.TaskGroupHandle :: any):Add(result)
				end
			end
		end
	else
		ErrorHandler.RaiseUsageError("Mode.Add: expected Rule, Task, Mode, or function")
	end

	return self
end

function ModeMethods:Provide(providerOrValues: any): any
	local rec = Records.GetModeRecord(self)
	if rec == nil or rec.Destroyed then
		ErrorHandler.RaiseUsageError("Mode.Provide: mode is destroyed")
	end
	if type(providerOrValues) ~= "function" and type(providerOrValues) ~= "table" then
		ErrorHandler.RaiseUsageError("Mode.Provide: providerOrValues must be a function or table")
	end
	table.insert((rec :: ModeRecord).Providers, providerOrValues)
	return self
end

function ModeMethods:Guard(to: string, guard: any, opts: Types.GuardOptions?): any
	local rec = Records.GetModeRecord(self)
	if rec == nil or rec.Destroyed then
		ErrorHandler.RaiseUsageError("Mode.Guard: mode is destroyed")
	end
	if type(to) ~= "string" or #to == 0 then
		ErrorHandler.RaiseUsageError("Mode.Guard: to must be a non-empty string")
	end
	if not Store.IsStore(guard) and type(guard) ~= "function" then
		ErrorHandler.RaiseUsageError("Mode.Guard: guard must be a Store or function")
	end

	local priority = 0
	local reason: string? = nil
	local deferred = false
	local data: unknown? = nil

	if opts ~= nil then
		if type(opts) ~= "table" then
			ErrorHandler.RaiseUsageError("Mode.Guard: opts must be a table or nil")
		end
		if opts.Priority ~= nil then
			if type(opts.Priority) ~= "number" then
				ErrorHandler.RaiseUsageError("Mode.Guard: Priority must be a number or nil")
			end
			priority = opts.Priority
		end
		if opts.Reason ~= nil then
			if type(opts.Reason) ~= "string" then
				ErrorHandler.RaiseUsageError("Mode.Guard: Reason must be a string or nil")
			end
			reason = opts.Reason
		end
		if opts.Defer ~= nil then
			if type(opts.Defer) ~= "boolean" then
				ErrorHandler.RaiseUsageError("Mode.Guard: Defer must be a boolean or nil")
			end
			deferred = opts.Defer
		end
		data = opts.Data
	end

	local modeRecord = rec :: ModeRecord
	modeRecord.GuardInsertCount += 1
	table.insert(modeRecord.Guards, {
		To = to,
		GuardValue = guard,
		Priority = priority,
		InsertIdx = modeRecord.GuardInsertCount,
		Reason = reason,
		Defer = deferred,
		Data = data,
	})
	return self
end

function ModeMethods:TaskGroup(): any
	local rec = Records.GetModeRecord(self)
	if rec == nil then
		ErrorHandler.RaiseUsageError("Mode.TaskGroup: invalid mode handle")
	end
	local modeRecord = rec :: ModeRecord
	if modeRecord.TaskGroupHandle == nil then
		modeRecord.TaskGroupHandle = Task.Group()
	end
	return modeRecord.TaskGroupHandle
end

function ModeMethods:Tag(label: string): any
	local rec = Records.GetModeRecord(self)
	if rec == nil or rec.Destroyed then
		ErrorHandler.RaiseUsageError("Mode.Tag: mode is destroyed")
	end
	if type(label) ~= "string" then
		ErrorHandler.RaiseUsageError("Mode.Tag: label must be a string")
	end
	(rec :: ModeRecord).Label = label
	return self
end

function ModeMethods:IsActive(): boolean
	local rec = Records.GetModeRecord(self)
	if rec == nil then return false end
	local modeRecord = rec :: ModeRecord
	local fsmRecord = Records.GetFSMRecord(modeRecord.FSMHandle)
	if fsmRecord == nil then return false end
	for _, m in fsmRecord.ActivePath do
		if m == modeRecord.RegistryName then return true end
	end
	return false
end

function ModeMethods:IsDestroyed(): boolean
	local rec = Records.GetModeRecord(self)
	if rec == nil then return true end
	return (rec :: ModeRecord).Destroyed
end

function ModeMethods:Destroy(): ()
	local rec = Records.GetModeRecord(self)
	if rec == nil or rec.Destroyed then return end

	local modeRecord = rec :: ModeRecord

	if modeRecord.ActiveCtx ~= nil then
		ErrorHandler.RaiseUsageError("Mode.Destroy: cannot destroy active mode")
	end

	local fsmRecord = Records.GetFSMRecord(modeRecord.FSMHandle)
	if fsmRecord ~= nil then
		fsmRecord.Modes[modeRecord.RegistryName] = nil
	end

	for _, ruleHandle in modeRecord.AttachedRules do
		if Rule.IsRule(ruleHandle) then
			(ruleHandle :: any):Destroy()
		end
	end
	table.clear(modeRecord.AttachedRules)
	table.clear(modeRecord.AttachedRuleSet)

	if modeRecord.TaskGroupHandle ~= nil then
		modeRecord.TaskGroupHandle:Destroy(Task.Reason.ModeExit)
		modeRecord.TaskGroupHandle = nil
	end

	table.clear(modeRecord.OnEnterFns)
	table.clear(modeRecord.OnExitFns)
	table.clear(modeRecord.OnUpdateFns)
	table.clear(modeRecord.Guards)
	table.clear(modeRecord.Providers)
	table.clear(modeRecord.AddedFactories)

	modeRecord.Destroyed = true
end

-- ── Public API ────────────────────────────────────────────────────────────────

local FSM = {}

FSM.ExitOrdering = PolicyHelpers.ExitOrdering
FSM.Deferral = PolicyHelpers.Deferral

function FSM.New<Ctx>(ctx: Context.Context<Ctx> | { [any]: any }, opts: Types.PartialPolicy?): Types.FSM<Ctx>
	if ctx == nil or (type(ctx) ~= "table" and not Context.IsContext(ctx)) then
		ErrorHandler.RaiseUsageError("FSM.New: ctx must be a table or Context")
	end
	if opts ~= nil then
		local ok, msg = PolicyHelpers.ValidatePolicy(opts)
		if not ok then
			ErrorHandler.RaiseUsageError("FSM.New: " .. (msg :: string))
		end
	end

	local ctxHandle: Context.Context<Ctx>
	if Context.IsContext(ctx) then
		ctxHandle = ctx :: Context.Context<Ctx>
	else
		ctxHandle = Context.Root(ctx :: { [any]: any }) :: Context.Context<Ctx>
	end

	local defaults = PolicyHelpers.MakeDefaultPolicy()
	if opts ~= nil then
		for k, v in opts :: any do
			(defaults :: any)[k] = v
		end
	end

	local activeWritable = Store.Value("")
	local activeReadonly = Store.Readonly(activeWritable)
	local transitionSignal = Signal.New()

	local fsmRecord: FSMRecord = {
		Destroyed = false,
		Disposing = false,
		Started = false,
		Transitioning = false,
		CtxHandle = ctxHandle,
		Modes = {},
		ActivePath = {},
		HistoryMap = {},
		Policy = defaults,
		_activeStoreWritable = activeWritable,
		ActiveStore = activeReadonly,
		_isActiveStores = {},
		TransitionSignal = transitionSignal,
		PendingSwitch = nil,
		DeferScheduled = false,
		SwitchQueue = {},
	}

	return Records.CreateFSMHandle(fsmRecord, fsmMeta) :: Types.FSM<Ctx>
end

function FSM.IsFSM(value: unknown): boolean
	return Records.ValueIsFSMHandle(value)
end

function FSM.IsMode(value: unknown): boolean
	return Records.ValueIsModeHandle(value)
end

function FSM.DefaultPolicy(): Types.Policy
	return PolicyHelpers.MakeDefaultPolicy() :: Types.Policy
end

function FSM.ValidatePolicy(policy: Types.PartialPolicy): (boolean, string?)
	return PolicyHelpers.ValidatePolicy(policy)
end

function FSM.SetTracer(fn: ((Types.FSMTraceEvent) -> ())?): ()
	if fn ~= nil and type(fn) ~= "function" then
		ErrorHandler.RaiseUsageError("FSM.SetTracer: fn must be a function or nil")
	end
	activeTracer = fn
end

return table.freeze(FSM) :: Types.FSMModuleType

