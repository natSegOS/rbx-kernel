--!strict

local Records = require(script.Parent._Records)

type FSMRecord = Records.FSMRecord
type ModeRecord = Records.ModeRecord

local PathComputation = {}

function PathComputation.GetModeParentName(fsmRecord: FSMRecord, modeRecord: ModeRecord): string?
	if modeRecord.ParentHandle ~= nil then
		local parentRec = Records.GetModeRecord(modeRecord.ParentHandle)
		return if parentRec ~= nil then parentRec.RegistryName else nil
	end
	local name = modeRecord.RegistryName
	local dotPos = string.find(name, "%.[^%.]*$")
	if dotPos ~= nil then
		local possibleParent = string.sub(name, 1, dotPos - 1)
		if fsmRecord.Modes[possibleParent] ~= nil then
			return possibleParent
		end
	end
	return nil
end

function PathComputation.ComputePath(fsmRecord: FSMRecord, modeName: string): { string }
	local path: { string } = {}
	local current: string? = modeName
	local visited: { [string]: boolean } = {}
	while current ~= nil do
		if visited[current] then break end
		visited[current] = true
		table.insert(path, 1, current)
		local modeHandle = fsmRecord.Modes[current]
		if modeHandle == nil then break end
		local modeRecord = Records.GetModeRecord(modeHandle)
		if modeRecord == nil then break end
		current = PathComputation.GetModeParentName(fsmRecord, modeRecord)
	end
	return path
end

function PathComputation.FindLCA(fromPath: { string }, toPath: { string }): number
	local lcaIdx = 0
	local minLen = math.min(#fromPath, #toPath)
	for i = 1, minLen do
		if fromPath[i] == toPath[i] then
			lcaIdx = i
		else
			break
		end
	end
	return lcaIdx
end

function PathComputation.HasCycle(modeHandle: any, candidateParentHandle: any): boolean
	local current = candidateParentHandle
	local visited: { [any]: boolean } = {}
	while current ~= nil do
		if current == modeHandle then return true end
		if visited[current] then break end
		visited[current] = true
		local rec = Records.GetModeRecord(current)
		if rec == nil then break end
		current = rec.ParentHandle
	end
	return false
end

return table.freeze(PathComputation)

