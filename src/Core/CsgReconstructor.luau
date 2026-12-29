--!nonstrict
-- Reconstructs PartOperation instances (UnionOperation, IntersectOperation,
-- NegateOperation) from embedded ChildData / ChildData2 / AssetData RBXM(X)
-- payloads or an injectable cloud AssetFetcher, using GeometryService and
-- PartOperation:SubstituteGeometry so original instance identity, transforms,
-- attributes, tags, children and properties are preserved.
--
-- All state is per-load (passed via `ctx._csg`), with no global caches and no
-- circular dependency on Loader (`Loader` supplies `loadNested`).

local CsgInspector = require(script.Parent.Parent.Serialization.CsgInspector)
local PropertyParser = require(script.Parent.Parent.Serialization.PropertyParser)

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
})

function CsgReconstructor.isPartOperation(className: string?): boolean
	return className ~= nil and PART_OPERATION_CLASSES[className] == true
end

local function ensureState(ctx)
	local state = ctx._csg
	if not state then
		state = { Depth = 0, Operations = 0, Parts = 0, NegatedSolids = {} }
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

local CSG_PROPERTY_NAMES = {
	ChildData = true,
	ChildData2 = true,
	MeshData = true,
	MeshData2 = true,
	PhysicsData = true,
	PhysicalConfigData = true,
	AssetData = true,
	AssetId = true,
}

-- Collects all CSG-related property values in a single pass over item.Properties.
local function collectCsgProperties(ctx, item, info)
	local values = {}
	for _, record in ipairs(item.Properties) do
		local name = record.Name
		if CSG_PROPERTY_NAMES[name] and values[name] == nil and not PropertyParser.isEmpty(record) then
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

local function fetchCloudAsset(ctx, assetId: number, info, maxSize: number): (string?, string?)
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
	if type(result) == "string" then
		if #result > maxSize then
			return nil, ("PartOperationAsset %d exceeds size limit (%d > %d)"):format(assetId, #result, maxSize)
		end
		return result, nil
	end
	return nil, "AssetFetcher returned unsupported result type: " .. typeof(result)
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
	-- Minimal mocks without IsA: treat known part classes as BasePart.
	local cls = inst.ClassName
	return cls == "Part" or cls == "WedgePart" or cls == "CornerWedgePart"
		or cls == "TrussPart" or cls == "MeshPart"
		or cls == "UnionOperation" or cls == "IntersectOperation" or cls == "NegateOperation"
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

local function combineSolids(ctx, state, geometryService, opClass: string, children, target, info)
	local positives = {}
	local negatives = {}
	local extras = {}
	for _, child in ipairs(children) do
		if isBasePartLike(child) then
			if isNegated(child) then
				-- GeometryService:SubtractAsync rejects NegateOperation directly
				-- ("One of the primitives was of unknown type (error -4)"), so
				-- feed its reconstructed positive solid instead.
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
	end

	if #positives == 0 then
		ctx.Diagnostics:warn(info, "CsgNoPositiveParts",
			opClass .. " has no positive constituent BaseParts to reconstruct")
		return nil, extras
	end

	local options = {
		CollisionFidelity = readEnum(target, "CollisionFidelity", Enum.CollisionFidelity.Default),
		RenderFidelity = readEnum(target, "RenderFidelity", Enum.RenderFidelity.Automatic),
		SplitApart = false,
	}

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

-- Reconstructs geometry for `target` (a PartOperation already populated with
-- its serialized properties) from its normalized `item`.
-- `loadNested(ctx, data, format)` parses and builds the embedded RBXM/RBXMX
-- document using the shared Loader pipeline while keeping `ctx` diagnostics.
function CsgReconstructor.reconstruct(ctx, target, item, loadNested)
	if not CsgReconstructor.isPartOperation(item.Class) then
		return false
	end
	local info = { Class = item.Class, Referent = item.Referent, Instance = target.Name }
	local limits = ctx.Options.Limits
	local maxPayload = limits.MaxCsgPayloadSize
	local state = ensureState(ctx)

	local csgProps = collectCsgProperties(ctx, item, info)

	-- Always classify MeshData / PhysicsData payloads for diagnostics.
	inspectMetadata(ctx, csgProps, info, maxPayload)

	-- 1. Select locally embedded child geometry (ChildData / ChildData2 / AssetData).
	local selected, inspected = CsgInspector.selectChildPayload({
		{ Name = "ChildData", Data = csgProps.ChildData },
		{ Name = "ChildData2", Data = csgProps.ChildData2 },
		{ Name = "AssetData", Data = csgProps.AssetData },
	}, maxPayload)

	for _, entry in ipairs(inspected) do
		if entry.Kind == "TooLarge" then
			local scoped = table.clone(info)
			scoped.Property = entry.Name
			ctx.Diagnostics:fail(scoped, "CsgLimitExceeded", entry.Error)
			return false
		elseif entry.Kind == "Unknown" then
			local scoped = table.clone(info)
			scoped.Property = entry.Name
			ctx.Diagnostics:warn(scoped, "CsgUnsupportedPayload",
				entry.Name .. " is not a recognized RBXM/RBXMX payload")
		end
	end

	-- 2. Cloud-backed fallback via injectable AssetFetcher when no embedded geometry.
	if selected == nil then
		local assetId = CsgInspector.parseAssetId(csgProps.AssetId)
		if assetId then
			local fetched, fetchErr = fetchCloudAsset(ctx, assetId, info, limits.MaxCloudAssetSize)
			if fetched then
				local cloudInfo = CsgInspector.inspectChildData(fetched, limits.MaxCloudAssetSize)
				if cloudInfo.Kind == "RBXM" or cloudInfo.Kind == "RBXMX" then
					selected = { Name = "AssetId:" .. tostring(assetId), Data = fetched, Format = cloudInfo.Format, Info = cloudInfo }
				else
					ctx.Diagnostics:warn(info, "CsgCloudAssetInvalid",
						("PartOperationAsset %d payload is not valid RBXM/RBXMX (%s)"):format(assetId, cloudInfo.Kind))
				end
			else
				ctx.Diagnostics:warn(info, "CsgAssetUnavailable", fetchErr)
			end
		end
	end

	if selected == nil then
		return false
	end

	-- 3. Recursion guard.
	if state.Depth >= limits.MaxCsgDepth then
		ctx.Diagnostics:fail(info, "CsgLimitExceeded",
			("CSG recursion depth limit exceeded (%d)"):format(limits.MaxCsgDepth))
		return false
	end

	-- 4. Need GeometryService to compute Boolean operations.
	local geometryService = ctx:getService("GeometryService")
	if not geometryService then
		ctx.Diagnostics:warn(info, "CsgGeometryUnavailable",
			"GeometryService is unavailable; leaving " .. item.Class .. " as bounding box")
		return false
	end

	-- 5. Decode nested RBXM/RBXMX with the shared Loader pipeline.
	state.Depth += 1
	local nestedRoots, nestedErr
	local okLoad, loadResult = pcall(function()
		return loadNested(ctx, selected.Data, selected.Format)
	end)
	state.Depth -= 1
	if not okLoad then
		ctx.Diagnostics:fail(info, "CsgNestedLoadFailed",
			("failed to parse %s: %s"):format(selected.Name, tostring(loadResult)))
		return false
	end
	nestedRoots = loadResult
	if type(nestedRoots) ~= "table" or #nestedRoots == 0 then
		ctx.Diagnostics:warn(info, "CsgEmptyChildData",
			selected.Name .. " decoded no constituent instances")
		return false
	end

	-- Enforce constituent part count limit across the nested roots.
	state.Parts += #nestedRoots
	if state.Parts > limits.MaxCsgParts then
		destroyAll(nestedRoots)
		ctx.Diagnostics:fail(info, "CsgLimitExceeded",
			("CSG constituent part limit exceeded (%d)"):format(limits.MaxCsgParts))
		return false
	end

	-- 6. Combine constituent solids respecting Union / Intersect / Negate semantics.
	local reconstructed, intermediates, fromNested = combineSolids(ctx, state, geometryService, item.Class, nestedRoots, target, info)
	if not reconstructed then
		destroyAll(intermediates)
		destroyAll(nestedRoots)
		return false
	end

	-- For NegateOperation, keep the reconstructed positive solid for the parent's
	-- SubtractAsync (which rejects NegateOperation instances directly).
	if item.Class == "NegateOperation" then
		local solid = reconstructed
		-- If `solid` is a child part that will be destroyed below, clone it.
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
		-- Ensure the solid carries the NegateOperation's outer Size/CFrame if needed.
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
		-- Do not destroy `solid` yet; parent combineSolids will destroy it.
		for _, inst in ipairs(intermediates) do
			if inst ~= solid then
				pcall(function() inst:Destroy() end)
			end
		end
		destroyAll(nestedRoots)
		ctx.Diagnostics:increment("CsgReconstructed")
		return true
	end

	-- 7. Transfer reconstructed geometry onto the original PartOperation via
	--    SubstituteGeometry, preserving identity, CFrame, PivotOffset, attributes,
	--    tags, children, and restoring outer nonuniform Size.
	local savedSize = nil
	pcall(function()
		local s = target.Size
		if s and (s.X > 0 or s.Y > 0 or s.Z > 0) then
			savedSize = s
		end
	end)

	local substituted = false
	if type(target.SubstituteGeometry) == "function" then
		local okSub, errSub = pcall(function()
			target:SubstituteGeometry(reconstructed)
		end)
		if okSub then
			substituted = true
			if savedSize then
				pcall(function()
					target.Size = savedSize
				end)
			end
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
