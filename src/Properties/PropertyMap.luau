--!nonstrict
-- Maps a serialized property name to how it should be applied.
--
--   string -> real API property name (serialized name differs from the API)
--   false  -> deliberately skipped (explicit sentinel; see SkipReasons)
--   absent -> default: capitalise the first letter and assign directly
--
-- `false` is kept as the sentinel on purpose: a `nil` entry is
-- indistinguishable from "absent" and would silently fall through to the
-- default path (this was a real bug in the original loader).

local PropertyMap = {}

PropertyMap.Map = {
	["size"] = "Size",
	["shape"] = "Shape",
	-- legacy Part.FormFactor was serialized under this name; the API name is FormFactor
	["formFactorRaw"] = "FormFactor",
	["Color3uint8"] = "Color",
	["MaterialVariantSerialized"] = "MaterialVariant",
	["Part0Internal"] = "Part0",
	["Part1Internal"] = "Part1",

	-- CSG binary payloads: consumed by Core/CsgReconstructor on PartOperations,
	-- skipped with diagnostics on non-PartOperation classes.
	["AttributesSerialize"] = false,
	["PhysicsData"] = false,
	["PhysicalConfigData"] = false,
	["MeshData"] = false,
	["MeshData2"] = false,
	["ChildData"] = false,
	["ChildData2"] = false,
	["AssetData"] = false,

	-- Roblox-security-gated / engine-owned
	["Capabilities"] = false,
	["DefinesCapabilities"] = false,
	["SourceAssetId"] = false,
	["UniqueId"] = false,
	["ScriptGuid"] = false,
	["LocalizationMatchIdentifier"] = false,
	["LocalizationMatchedSourceText"] = false,
	["TexturePack"] = false,
	["TexturePackMetadata"] = false,

	-- applied by InstanceFactory before the property loop
	["Source"] = false,
	["RunContext"] = false,
}

PropertyMap.SkipReasons = {
	AttributesSerialize = "Attributes use an undocumented packed binary format",
	PhysicsData = "CSG PhysicsData is an undocumented binary format; unions will look like their bounding box",
	PhysicalConfigData = "CSG PhysicalConfigData is consumed by CsgReconstructor on PartOperations",
	MeshData = "CSG mesh data is an undocumented binary format",
	MeshData2 = "CSG mesh data is an undocumented binary format",
	ChildData = "CSG child data is consumed by CsgReconstructor on PartOperations",
	ChildData2 = "CSG child data is consumed by CsgReconstructor on PartOperations",
	AssetData = "CSG AssetData is consumed by CsgReconstructor on PartOperations",
	Capabilities = "SecurityCapabilities cannot be written without Roblox security permission",
	DefinesCapabilities = "SecurityCapabilities cannot be written without Roblox security permission",
	SourceAssetId = "read-only; engine assigns it",
	UniqueId = "read-only; engine assigns it",
	ScriptGuid = "internal; not scriptable",
	LocalizationMatchIdentifier = "internal localization bookkeeping; not scriptable",
	LocalizationMatchedSourceText = "internal localization bookkeeping; not scriptable",
	TexturePack = "legacy property; not settable",
	TexturePackMetadata = "legacy property; not settable",
	Source = "only valid on script classes, where InstanceFactory applies it",
	RunContext = "only valid on Script, where InstanceFactory applies it",
}

-- Skipped because the format is undocumented. Skipped silently when the blob
-- is empty (nothing is lost), reported as unsupported otherwise.
PropertyMap.Unsupported = {
	AttributesSerialize = true,
	PhysicsData = true,
	PhysicalConfigData = true,
	MeshData = true,
	MeshData2 = true,
	ChildData = true,
	ChildData2 = true,
	AssetData = true,
}

-- Resolution is per property *name*, but every property of every instance asks.
-- Results are memoized; the memo is bounded because names come from untrusted
-- files, and is cleared whenever the map is changed.
local MEMO_LIMIT = 4096
local memo = {}
local memoSize = 0

-- Returns "Skip", reason, isUnsupported  |  "Rename", apiName  |  "Default", apiName
function PropertyMap.resolve(serializedName: string)
	local hit = memo[serializedName]
	if hit then
		return hit[1], hit[2], hit[3]
	end
	local action, target, unsupported
	local mapped = PropertyMap.Map[serializedName]
	if mapped == false then
		action, target, unsupported = "Skip",
			PropertyMap.SkipReasons[serializedName] or "explicitly skipped",
			PropertyMap.Unsupported[serializedName] == true
	elseif type(mapped) == "string" then
		action, target = "Rename", mapped
	else
		action, target = "Default", (string.gsub(serializedName, "^%l", string.upper))
	end
	if memoSize < MEMO_LIMIT then
		memoSize += 1
		memo[serializedName] = { action, target, unsupported }
	end
	return action, target, unsupported
end

-- Extension point: register(name, "ApiName") or register(name, false, reason, unsupported?)
function PropertyMap.register(serializedName: string, target, reason: string?, unsupported: boolean?)
	table.clear(memo)
	memoSize = 0
	PropertyMap.Map[serializedName] = target
	if target == false then
		PropertyMap.SkipReasons[serializedName] = reason or "explicitly skipped"
		PropertyMap.Unsupported[serializedName] = unsupported or nil
	end
end

return PropertyMap
