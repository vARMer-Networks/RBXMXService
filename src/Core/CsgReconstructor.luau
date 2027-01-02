--!nonstrict
-- Reconstructs PartOperation instances (UnionOperation, IntersectOperation,
-- NegateOperation) from embedded ChildData / ChildData2 / AssetData payloads
-- or an injectable cloud AssetFetcher, using GeometryService and
-- PartOperation:SubstituteGeometry so original instance identity, transforms,
-- PivotOffset, attributes, tags, children and properties are preserved.
--
-- All state is per-load (stored in `ctx._csg`), with no global caches and no
-- circular dependency on Loader (`Loader` supplies `loadNested`).

local CsgInspector = require(script.Parent.Parent.Serialization.CsgInspector)
local PartOperationAsset = require(script.Parent.Parent.Serialization.PartOperationAsset)
local PropertyParser = require(script.Parent.Parent.Serialization.PropertyParser)
local EnumParser = require(script.Parent.Parent.Serialization.EnumParser)
local TypeRegistry = require(script.Parent.Parent.Properties.TypeRegistry)

local CsgReconstructor = {}

local PART_OPERATION_CLASSES = {
	UnionOperation = true,
	IntersectOperation = true,
	NegateOperation = true,
}

CsgReconstructor.CONSUMED_PROPERTIES = table.freeze({
	ChildData = true,
	ChildData2 = true,
	MeshData = true,
	MeshData2 = true,
	PhysicsData = true,
	PhysicalConfigData = true,
	AssetData = true,
	AssetId = true,
})

local CONTAINER_CLASSES = {
	Model = true,
	Folder = true,
}

local LIMIT_MARKER = "__vLoaderCsgLimit"

function CsgReconstructor.isPartOperation(className: string?): boolean
	return className ~= nil and PART_OPERATION_CLASSES[className] == true
end

local function ensureState(ctx)
	local state = ctx._csg
	if not state then
		state = { Depth = 0, Operations = 0, Parts = 0, NegatedSolids = {}, Counted = {} }
		ctx._csg = state
	end
	return state
end

local function destroyAll(instances)
	for _, inst in ipairs(instances) do
		pcall(function()
			inst:Destroy()
		end)
	end
end

-- Collects all CSG-related property values in a single pass over item.Properties.
local function collectCsgProperties(ctx, item, info)
	local values = {}
	for _, record in ipairs(item.Properties) do
		local name = record.Name
		if CsgReconstructor.CONSUMED_PROPERTIES[name] and values[name] == nil and not PropertyParser.isEmpty(record) then
			local scoped = table.clone(info)
			scoped.Property = name
			scoped.Type = record.Type
			local status, value = PropertyParser.decode(ctx.Registry, ctx, record, scoped)
			if status == PropertyParser.Status.Ok then
				values[name] = value
			elseif status == PropertyParser.Status.Invalid then
				ctx.Diagnostics:fail(scoped, "InvalidValue", tostring(value))
			elseif status == PropertyParser.Status.Unsupported then
				ctx.Diagnostics:unsupported(scoped, tostring(value))
			end
		end
	end
	return values
end

local function inspectMetadata(ctx, values, info, maxPayload: number)
	local debugMode = ctx.Options.Debug == true
	for _, name in ipairs({ "MeshData", "MeshData2" }) do
		local raw = values[name]
		if type(raw) == "string" and #raw > 0 then
			local meta = CsgInspector.inspectMesh(raw, maxPayload)
			if meta.Error then
				local scoped = table.clone(info)
				scoped.Property = name
				ctx.Diagnostics:warn(scoped, "CsgMeshFormat", meta.Error)
			elseif debugMode then
				ctx.Diagnostics:log(("%s.%s: %s v%s (%d bytes)"):format(
					tostring(info.Class), name, tostring(meta.Kind), tostring(meta.Version), meta.Size))
			end
		end
	end
	for _, name in ipairs({ "PhysicsData", "PhysicalConfigData" }) do
		local raw = values[name]
		if type(raw) == "string" and #raw > 0 then
			local meta = CsgInspector.inspectPhysics(raw, maxPayload, debugMode)
			if meta.Error then
				local scoped = table.clone(info)
				scoped.Property = name
				ctx.Diagnostics:warn(scoped, "CsgPhysicsFormat", meta.Error)
			elseif debugMode then
				ctx.Diagnostics:log(("%s.%s: %s v%s (%d bytes%s)"):format(
					tostring(info.Class), name, tostring(meta.Kind), tostring(meta.Version), meta.Size,
					meta.Compression and (", " .. meta.Compression) or ""))
			end
		end
	end
end

local function fetchCloudAsset(ctx, assetId: number, maxSize: number): (string?, string?)
	local fetcher = ctx:getService("AssetFetcher")
	if not fetcher then
		return nil, "no AssetFetcher service configured for PartOperationAsset " .. tostring(assetId)
	end
	local ok, result
	if type(fetcher) == "function" then
		ok, result = pcall(fetcher, assetId, maxSize)
	elseif type(fetcher) == "table" and type(fetcher.FetchPartOperationAssetAsync) == "function" then
		ok, result = pcall(function()
			return fetcher:FetchPartOperationAssetAsync(assetId, maxSize)
		end)
	else
		return nil, "AssetFetcher must be a function or provide FetchPartOperationAssetAsync"
	end
	if not ok then
		return nil, "AssetFetcher failed for asset " .. tostring(assetId) .. ": " .. tostring(result)
	end
	if result == nil then
		return nil, "PartOperationAsset " .. tostring(assetId) .. " returned nil"
	end
	if type(result) ~= "string" then
		return nil, "AssetFetcher returned unsupported result type: " .. typeof(result)
	end
	if #result == 0 then
		return nil, "PartOperationAsset " .. tostring(assetId) .. " returned an empty payload"
	end
	if #result > maxSize then
		return nil, ("PartOperationAsset %d exceeds size limit (%d > %d)"):format(assetId, #result, maxSize)
	end
	return result, nil
end

local function isNegated(inst): boolean
	if inst.ClassName == "NegateOperation" then
		return true
	end
	local ok, tagged = pcall(function()
		return inst:HasTag("rbxNegated")
	end)
	return ok and tagged == true
end

local function isBasePartLike(inst): boolean
	if typeof(inst) ~= "Instance" then
		return false
	end
	local ok, result = pcall(function()
		return inst:IsA("BasePart")
	end)
	if ok then
		return result
	end
	local cls = inst.ClassName
	return cls == "Part" or cls == "WedgePart" or cls == "CornerWedgePart"
		or cls == "TrussPart" or cls == "MeshPart"
		or cls == "UnionOperation" or cls == "IntersectOperation" or cls == "NegateOperation"
end

-- Collects constituent BaseParts from nested roots, descending into Model and
-- Folder containers without recursing into another BasePart's children.
local function collectConstituentParts(nestedRoots)
	local parts = {}
	local seen = {}
	local stack = {}
	for i = #nestedRoots, 1, -1 do
		table.insert(stack, nestedRoots[i])
	end
	while #stack > 0 do
		local inst = table.remove(stack)
		if not seen[inst] then
			seen[inst] = true
			if isBasePartLike(inst) then
				table.insert(parts, inst)
			elseif CONTAINER_CLASSES[inst.ClassName] then
				local ok, children = pcall(function()
					return inst:GetChildren()
				end)
				if ok and type(children) == "table" then
					for i = #children, 1, -1 do
						table.insert(stack, children[i])
					end
				end
			end
		end
	end
	return parts
end

local function readEnum(instance, propName: string, fallback)
	local ok, val = pcall(function()
		return instance[propName]
	end)
	if ok and val ~= nil then
		return val
	end
	return fallback
end

-- Reads CollisionFidelity / RenderFidelity from serialized item.Properties
-- rather than the live PartOperation, because Studio ignores writing
-- CollisionFidelity onto an empty PartOperation before SubstituteGeometry.
local function readSerializedFidelity(ctx, item, name: string, enumType, fallback, info)
	for _, record in ipairs(item.Properties) do
		if record.Name == name then
			local scoped = table.clone(info)
			scoped.Property = name
			scoped.Type = record.Type
			local status, value = PropertyParser.decode(ctx.Registry, ctx, record, scoped)
			if status == PropertyParser.Status.Ok then
				if TypeRegistry.markerOf(value) == "Deferred" then
					local enumItem = EnumParser.fromEnum(enumType, value.Number)
					if enumItem then
						return enumItem
					end
				elseif typeof(value) == "EnumItem" and value.EnumType == enumType then
					return value
				end
			end
			break
		end
	end
	return fallback
end

local function runBooleanOp(ctx, state, geometryService, method: string, base, others, options, info)
	local limits = ctx.Options.Limits
	if state.Operations >= limits.MaxCsgOperations then
		ctx.Diagnostics:fail(info, "CsgLimitExceeded",
			("CSG operation limit exceeded (%d)"):format(limits.MaxCsgOperations))
		return nil
	end
	state.Operations += 1
	local fn = geometryService[method]
	if type(fn) ~= "function" then
		ctx.Diagnostics:warn(info, "CsgGeometryUnavailable", "GeometryService." .. method .. " is unavailable")
		return nil
	end
	local ok, result = pcall(function()
		return fn(geometryService, base, others, options)
	end)
	if not ok then
		ctx.Diagnostics:fail(info, "CsgReconstructionFailed",
			("GeometryService:%s failed: %s"):format(method, tostring(result)))
		return nil
	end
	if type(result) ~= "table" or #result == 0 then
		ctx.Diagnostics:warn(info, "CsgEmptyResult",
			("GeometryService:%s returned no geometry"):format(method))
		return nil
	end
	return result
end

local function combineSolids(ctx, state, geometryService, opClass: string, children, options, info)
	local positives = {}
	local negatives = {}
	local extras = {}
	for _, child in ipairs(children) do
		if isNegated(child) then
			-- GeometryService:SubtractAsync rejects NegateOperation directly
			-- ("One of the primitives was of unknown type (error -4)"), so feed
			-- its reconstructed positive solid instead.
			local solid = state.NegatedSolids[child]
			if solid ~= nil then
				table.insert(negatives, solid)
				state.NegatedSolids[child] = nil
				table.insert(extras, solid)
			elseif child.ClassName ~= "NegateOperation" then
				table.insert(negatives, child)
			else
				ctx.Diagnostics:warn(info, "CsgMissingNegatedSolid",
					"NegateOperation child has no reconstructed positive solid to subtract")
			end
		else
			table.insert(positives, child)
		end
	end

	if #positives == 0 then
		ctx.Diagnostics:warn(info, "CsgNoPositiveParts",
			opClass .. " has no positive constituent BaseParts to reconstruct")
		return nil, extras, false
	end

	local current = positives[1]
	local fromNested = true
	if #positives > 1 then
		local rest = table.create(#positives - 1)
		for i = 2, #positives do
			rest[i - 1] = positives[i]
		end
		local method = (opClass == "IntersectOperation") and "IntersectAsync" or "UnionAsync"
		local res = runBooleanOp(ctx, state, geometryService, method, current, rest, options, info)
		if not res then
			return nil, extras, false
		end
		current = res[1]
		fromNested = false
		for i = 1, #res do
			table.insert(extras, res[i])
		end
	end

	if #negatives > 0 then
		local res = runBooleanOp(ctx, state, geometryService, "SubtractAsync", current, negatives, options, info)
		if not res then
			return nil, extras, false
		end
		current = res[1]
		fromNested = false
		for i = 1, #res do
			table.insert(extras, res[i])
		end
	end

	return current, extras, fromNested
end

local function isLimitError(err): boolean
	return type(err) == "table" and rawget(err, LIMIT_MARKER) == true
end

local function uncountInstance(state, inst)
	if state.Counted[inst] then
		state.Counted[inst] = nil
		if state.Parts > 0 then
			state.Parts -= 1
		end
	end
	if state.NegatedSolids[inst] then
		state.NegatedSolids[inst] = nil
	end
end

local function loadCandidate(ctx, state, candidate, limits, loadNested)
	local createdStart = #ctx.Created
	local countedThisAttempt = {}
	local function onConstruct(instance)
		if isBasePartLike(instance) and not state.Counted[instance] then
			state.Counted[instance] = true
			state.Parts += 1
			table.insert(countedThisAttempt, instance)
			if state.Parts > limits.MaxCsgParts then
				error({
					[LIMIT_MARKER] = true,
					Message = ("CSG constituent part limit exceeded (%d)"):format(limits.MaxCsgParts),
				}, 0)
			end
		end
	end

	state.Depth += 1
	local ok, result = pcall(loadNested, ctx, candidate.Data, candidate.Format, onConstruct)
	state.Depth -= 1
	if not ok then
		-- Destroy any instances created by this failed candidate (including any
		-- nested CSG instances created within it) and roll back their accounting.
		for i = #ctx.Created, createdStart + 1, -1 do
			local inst = ctx.Created[i]
			ctx.Created[i] = nil
			uncountInstance(state, inst)
			pcall(function() inst:Destroy() end)
		end
		-- Safety net: also reverse any counted instance not recorded in ctx.Created.
		for _, inst in ipairs(countedThisAttempt) do
			uncountInstance(state, inst)
		end
		return nil, result
	end
	return result, nil
end

local function buildCandidateList(ctx, csgProps, info, maxPayload: number, limits)
	local candidates = {}

	-- 1. Direct ChildData / ChildData2 candidates (deterministic order).
	local direct, inspected = CsgInspector.collectChildCandidates({
		{ Name = "ChildData", Data = csgProps.ChildData },
		{ Name = "ChildData2", Data = csgProps.ChildData2 },
	}, maxPayload)
	for _, entry in ipairs(inspected) do
		if entry.Kind == "TooLarge" then
			local scoped = table.clone(info)
			scoped.Property = entry.Name
			ctx.Diagnostics:fail(scoped, "CsgLimitExceeded", entry.Error)
			return nil, true
		elseif entry.Kind == "Unknown" then
			local scoped = table.clone(info)
			scoped.Property = entry.Name
			ctx.Diagnostics:warn(scoped, "CsgUnsupportedPayload",
				entry.Name .. " is not a recognized RBXM/RBXMX payload")
		end
	end
	for _, entry in ipairs(direct) do
		table.insert(candidates, entry)
	end

	-- 2. Embedded AssetData (PartOperationAsset envelope or direct RBXM/RBXMX).
	local assetData = csgProps.AssetData
	if type(assetData) == "string" and #assetData > 0 then
		local decoded, err, cat = PartOperationAsset.decode(ctx, assetData, maxPayload, limits)
		if not decoded then
			local scoped = table.clone(info)
			scoped.Property = "AssetData"
			if cat == "TooLarge" then
				ctx.Diagnostics:fail(scoped, "CsgLimitExceeded", err)
				return nil, true
			end
			ctx.Diagnostics:warn(scoped, "CsgAssetInvalid", err)
		elseif decoded.Kind == "Envelope" then
			inspectMetadata(ctx, decoded.Metadata, info, maxPayload)
			for _, entry in ipairs(decoded.Candidates) do
				table.insert(candidates, entry)
			end
		elseif decoded.Kind == "Direct" then
			table.insert(candidates, { Name = "AssetData", Data = decoded.Data, Format = decoded.Format })
		end
	end

	-- 3. Cloud-backed AssetId via injectable AssetFetcher (only if no local
	--    candidates were found).
	if #candidates == 0 then
		local assetId = CsgInspector.parseAssetId(csgProps.AssetId)
		if assetId then
			local fetched, fetchErr = fetchCloudAsset(ctx, assetId, limits.MaxCloudAssetSize)
			if not fetched then
				ctx.Diagnostics:warn(info, "CsgAssetUnavailable", fetchErr)
			else
				local decoded, decErr, cat = PartOperationAsset.decode(ctx, fetched, limits.MaxCloudAssetSize, limits)
				if not decoded then
					if cat == "TooLarge" then
						ctx.Diagnostics:fail(info, "CsgLimitExceeded", decErr)
						return nil, true
					end
					ctx.Diagnostics:warn(info, "CsgCloudAssetInvalid",
						("PartOperationAsset %d: %s"):format(assetId, tostring(decErr)))
				elseif decoded.Kind == "Envelope" then
					inspectMetadata(ctx, decoded.Metadata, info, limits.MaxCloudAssetSize)
					for _, entry in ipairs(decoded.Candidates) do
						entry.Name = ("AssetId:%d.%s"):format(assetId, entry.Name)
						table.insert(candidates, entry)
					end
					if #decoded.Candidates == 0 then
						ctx.Diagnostics:warn(info, "CsgCloudAssetInvalid",
							("PartOperationAsset %d contains no valid ChildData/ChildData2"):format(assetId))
					end
				elseif decoded.Kind == "Direct" then
					table.insert(candidates, {
						Name = "AssetId:" .. tostring(assetId),
						Data = decoded.Data,
						Format = decoded.Format,
					})
				end
			end
		end
	end

	return candidates, false
end

-- Reconstructs geometry for `target` (a PartOperation already populated with
-- its serialized properties) from its normalized `item`.
-- `loadNested(ctx, data, format, onConstruct?)` parses and builds the embedded
-- RBXM/RBXMX document using the shared Loader pipeline.
function CsgReconstructor.reconstruct(ctx, target, item, loadNested)
	if not CsgReconstructor.isPartOperation(item.Class) then
		return false
	end
	local info = { Class = item.Class, Referent = item.Referent, Instance = target.Name }
	local limits = ctx.Options.Limits
	local maxPayload = limits.MaxCsgPayloadSize
	local state = ensureState(ctx)

	local csgProps = collectCsgProperties(ctx, item, info)
	inspectMetadata(ctx, csgProps, info, maxPayload)

	local candidates, aborted = buildCandidateList(ctx, csgProps, info, maxPayload, limits)
	if aborted or not candidates or #candidates == 0 then
		return false
	end

	if state.Depth >= limits.MaxCsgDepth then
		ctx.Diagnostics:fail(info, "CsgLimitExceeded",
			("CSG recursion depth limit exceeded (%d)"):format(limits.MaxCsgDepth))
		return false
	end

	local geometryService = ctx:getService("GeometryService")
	if not geometryService then
		ctx.Diagnostics:warn(info, "CsgGeometryUnavailable",
			"GeometryService is unavailable; leaving " .. item.Class .. " as bounding box")
		return false
	end

	-- Validate candidates in deterministic priority order; if one fails to
	-- parse, warn and fall through to the next candidate.
	local nestedRoots, selectedName = nil, nil
	local lastErr = nil
	for _, candidate in ipairs(candidates) do
		local roots, err = loadCandidate(ctx, state, candidate, limits, loadNested)
		if roots ~= nil then
			if #roots > 0 then
				nestedRoots = roots
				selectedName = candidate.Name
				break
			end
			ctx.Diagnostics:warn(info, "CsgCandidateRejected",
				candidate.Name .. " decoded no constituent instances")
		elseif isLimitError(err) then
			ctx.Diagnostics:fail(info, "CsgLimitExceeded", err.Message)
			return false
		else
			lastErr = err
			ctx.Diagnostics:warn(info, "CsgCandidateRejected",
				("candidate %s failed to load: %s"):format(candidate.Name, tostring(err)))
		end
	end

	if not nestedRoots then
		if lastErr ~= nil then
			ctx.Diagnostics:fail(info, "CsgNestedLoadFailed",
				"all CSG child candidates failed to load: " .. tostring(lastErr))
		end
		return false
	end

	local constituents = collectConstituentParts(nestedRoots)
	if #constituents == 0 then
		destroyAll(nestedRoots)
		ctx.Diagnostics:warn(info, "CsgEmptyChildData",
			tostring(selectedName) .. " contained no constituent BaseParts")
		return false
	end

	local geometryOptions = {
		CollisionFidelity = readSerializedFidelity(ctx, item, "CollisionFidelity", Enum.CollisionFidelity,
			readEnum(target, "CollisionFidelity", Enum.CollisionFidelity.Default), info),
		RenderFidelity = readSerializedFidelity(ctx, item, "RenderFidelity", Enum.RenderFidelity,
			readEnum(target, "RenderFidelity", Enum.RenderFidelity.Automatic), info),
		SplitApart = false,
	}

	local reconstructed, intermediates, fromNested = combineSolids(ctx, state, geometryService, item.Class, constituents, geometryOptions, info)
	if not reconstructed then
		destroyAll(intermediates)
		destroyAll(nestedRoots)
		return false
	end

	-- For NegateOperation, keep the reconstructed positive solid for the parent's
	-- SubtractAsync (which rejects NegateOperation instances directly).
	if item.Class == "NegateOperation" then
		local solid = reconstructed
		if fromNested then
			local okClone, cloned = pcall(function()
				return solid:Clone()
			end)
			if okClone and cloned then
				solid = cloned
				ctx:track(solid)
			else
				destroyAll(intermediates)
				destroyAll(nestedRoots)
				return false
			end
		end
		pcall(function()
			local s = target.Size
			if s and (s.X > 0 or s.Y > 0 or s.Z > 0) then
				solid.Size = s
			end
			if target.CFrame then
				solid.CFrame = target.CFrame
			end
		end)
		state.NegatedSolids[target] = solid
		for _, inst in ipairs(intermediates) do
			if inst ~= solid then
				pcall(function() inst:Destroy() end)
			end
		end
		destroyAll(nestedRoots)
		ctx.Diagnostics:increment("CsgReconstructed")
		return true
	end

	-- Snapshot outer transform/size before SubstituteGeometry, which preserves
	-- CFrame/PivotOffset/attributes/tags/children but overwrites Size with the
	-- unscaled source geometry's Size.
	local savedSize, savedCFrame, savedPivot = nil, nil, nil
	pcall(function()
		local s = target.Size
		if s and (s.X > 0 or s.Y > 0 or s.Z > 0) then
			savedSize = s
		end
		savedCFrame = target.CFrame
		savedPivot = target.PivotOffset
	end)

	local substituted = false
	if type(target.SubstituteGeometry) == "function" then
		local okSub, errSub = pcall(function()
			target:SubstituteGeometry(reconstructed)
		end)
		if okSub then
			substituted = true
			pcall(function()
				if savedSize then
					target.Size = savedSize
				end
				if savedCFrame and target.CFrame ~= savedCFrame then
					target.CFrame = savedCFrame
				end
				if savedPivot and target.PivotOffset ~= savedPivot then
					target.PivotOffset = savedPivot
				end
			end)
			ctx.Diagnostics:increment("CsgReconstructed")
		else
			ctx.Diagnostics:fail(info, "CsgSubstituteFailed",
				"SubstituteGeometry failed: " .. tostring(errSub))
		end
	else
		ctx.Diagnostics:warn(info, "CsgSubstituteUnavailable",
			"PartOperation:SubstituteGeometry is unavailable in this environment")
	end

	destroyAll(intermediates)
	destroyAll(nestedRoots)
	return substituted
end

return CsgReconstructor
