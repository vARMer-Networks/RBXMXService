--!nonstrict
-- Defensive limits applied while decoding untrusted RBXM binary data.
-- Every limit can be overridden through `options.Limits`; unknown keys and
-- non-positive values are rejected so a typo cannot silently disable a limit.

local Limits = {}

export type Limits = {
	MaxInputSize: number,        -- bytes of the whole file
	MaxDecompressedSize: number, -- total bytes of all chunks after decompression
	MaxChunkSize: number,        -- bytes of one chunk after decompression
	MaxChunks: number,           -- number of chunks in the file
	MaxInstances: number,        -- instances declared by INST chunks
	MaxProperties: number,       -- property values (instances x properties) across all PROP chunks
	MaxStringSize: number,       -- bytes of any single length-prefixed string
	MaxDepth: number,            -- hierarchy depth (a root is depth 1)
	MaxCsgDepth: number,         -- nested CSG ChildData / ChildData2 recursion depth
	MaxCsgParts: number,         -- total constituent parts decoded across CSG operations
	MaxCsgOperations: number,    -- total GeometryService Boolean operations per load
	MaxCsgPayloadSize: number,   -- bytes of a single embedded CSG payload
	MaxCloudAssetSize: number,   -- bytes of a fetched PartOperationAsset payload
}

Limits.Defaults = table.freeze({
	MaxInputSize = 256 * 1024 * 1024,
	MaxDecompressedSize = 512 * 1024 * 1024,
	MaxChunkSize = 256 * 1024 * 1024,
	MaxChunks = 500000,
	MaxInstances = 5000000,
	MaxProperties = 50000000,
	MaxStringSize = 64 * 1024 * 1024,
	MaxDepth = 4096,
	MaxCsgDepth = 16,
	MaxCsgParts = 512,
	MaxCsgOperations = 512,
	MaxCsgPayloadSize = 32 * 1024 * 1024,
	MaxCloudAssetSize = 32 * 1024 * 1024,
})

-- Returns a complete limits table (defaults overlaid with `overrides`) or
-- raises a descriptive error for an invalid override.
function Limits.resolve(overrides: any?): Limits
	local resolved: any = table.clone(Limits.Defaults)
	if overrides == nil then
		return resolved
	end
	if type(overrides) ~= "table" then
		error("[vLoader] option 'Limits' must be a table, got " .. type(overrides), 0)
	end
	for key, value in pairs(overrides) do
		if Limits.Defaults[key] == nil then
			error(("[vLoader] unknown limit '%s' in option 'Limits'"):format(tostring(key)), 0)
		end
		if type(value) ~= "number" or value ~= value or value <= 0 then
			error(("[vLoader] limit '%s' must be a positive number, got %s"):format(tostring(key), tostring(value)), 0)
		end
		resolved[key] = value
	end
	return resolved
end

return Limits
