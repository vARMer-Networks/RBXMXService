--!nonstrict
-- Decodes serialized PartOperationAsset envelopes (embedded in AssetData or
-- returned by an injectable AssetFetcher).
--
-- A PartOperationAsset is a standard RBXM/RBXMX document whose root item has
-- class "PartOperationAsset" and carries ChildData / ChildData2 (plus optional
-- MeshData / MeshData2 / PhysicsData / PhysicalConfigData). No undocumented
-- binary wrapper offsets are assumed: decoding reuses Core/Document,
-- Serialization/PropertyParser and Serialization/SharedStrings directly.

local Document = require(script.Parent.Parent.Core.Document)
local PropertyParser = require(script.Parent.PropertyParser)
local CsgInspector = require(script.Parent.CsgInspector)

local PartOperationAsset = {}

local ASSET_PROPS = {
	ChildData = true,
	ChildData2 = true,
	MeshData = true,
	MeshData2 = true,
	PhysicsData = true,
	PhysicalConfigData = true,
}

local function makeTempCtx(parentCtx, sharedValues)
	return {
		Options = parentCtx.Options,
		Diagnostics = parentCtx.Diagnostics,
		Registry = parentCtx.Registry,
		SharedStrings = sharedValues or {},
	}
end

local function extractProps(tempCtx, item)
	local out = {}
	for _, record in ipairs(item.Properties) do
		local name = record.Name
		if ASSET_PROPS[name] and out[name] == nil and not PropertyParser.isEmpty(record) then
			local status, value = PropertyParser.decode(tempCtx.Registry, tempCtx, record, {
				Class = item.Class,
				Referent = item.Referent,
				Property = name,
				Type = record.Type,
			})
			if status == PropertyParser.Status.Ok and type(value) == "string" then
				out[name] = value
			elseif status == PropertyParser.Status.Invalid then
				return nil, ("malformed %s in PartOperationAsset: %s"):format(name, tostring(value))
			end
		end
	end
	return out, nil
end

local function findAssetItem(items)
	local found = nil
	Document.walk(items, function(item)
		if found == nil and item.Class == "PartOperationAsset" then
			found = item
		end
	end)
	return found
end

-- Decodes `data` as a PartOperationAsset envelope (or reports that it is a
-- direct constituent RBXM/RBXMX document).
-- Returns a result table:
--   { Kind = "Envelope", Candidates = { { Name, Data, Format, Info } }, Metadata = { ... } }
-- | { Kind = "Direct", Data = string, Format = "binary" | "xml" }
-- | nil, errMessage, errorCategory
function PartOperationAsset.decode(ctx, data: any, maxSize: number?, limits: any?)
	if type(data) ~= "string" or #data == 0 then
		return nil, "PartOperationAsset payload is empty", "Empty"
	end
	if maxSize and #data > maxSize then
		return nil, ("PartOperationAsset exceeds size limit (%d > %d)"):format(#data, maxSize), "TooLarge"
	end
	local headInfo = CsgInspector.inspectChildData(data, maxSize)
	if headInfo.Kind ~= "RBXM" and headInfo.Kind ~= "RBXMX" then
		return nil, "PartOperationAsset is not a valid RBXM/RBXMX document (" .. headInfo.Kind .. ")", "Unsupported"
	end

	local model, readErr = Document.read(data, {
		Format = headInfo.Format,
		Limits = limits or ctx.Options.Limits,
		BinaryRegistry = ctx.Options.BinaryRegistry,
		FastXml = false,
	})
	if not model then
		return nil, "failed to parse PartOperationAsset: " .. tostring(readErr), "Malformed"
	end
	if model.SharedStrings and #model.SharedStrings.Errors > 0 then
		return nil, "PartOperationAsset SharedStrings error: " .. model.SharedStrings.Errors[1], "Malformed"
	end

	local assetItem = findAssetItem(model.Items)
	if not assetItem then
		-- Not wrapped in a PartOperationAsset item: treat as direct constituent
		-- RBXM/RBXMX document so callers returning raw ChildData still work.
		return {
			Kind = "Direct",
			Data = data,
			Format = headInfo.Format,
			Model = model,
		}, nil, nil
	end

	local tempCtx = makeTempCtx(ctx, model.SharedStrings and model.SharedStrings.Values or {})
	local props, propErr = extractProps(tempCtx, assetItem)
	if not props then
		return nil, propErr, "Malformed"
	end

	local candidates = {}
	for _, name in ipairs({ "ChildData", "ChildData2" }) do
		local raw = props[name]
		if type(raw) == "string" and #raw > 0 then
			local info = CsgInspector.inspectChildData(raw, maxSize)
			if info.Kind == "TooLarge" then
				return nil, ("PartOperationAsset.%s exceeds size limit (%d > %d)"):format(name, info.Size, maxSize), "TooLarge"
			elseif info.Kind == "RBXM" or info.Kind == "RBXMX" then
				table.insert(candidates, {
					Name = "PartOperationAsset." .. name,
					Data = raw,
					Format = info.Format,
					Info = info,
				})
			end
		end
	end

	return {
		Kind = "Envelope",
		Candidates = candidates,
		Metadata = {
			MeshData = props.MeshData,
			MeshData2 = props.MeshData2,
			PhysicsData = props.PhysicsData,
			PhysicalConfigData = props.PhysicalConfigData,
		},
	}, nil, nil
end

return PartOperationAsset
