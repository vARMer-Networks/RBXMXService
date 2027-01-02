--!nonstrict
-- Pure-Luau inspector for Roblox CSG serialization payloads:
--   * MeshData / MeshData2  (CSGMDL v2/v4/v8, 31-byte XOR cycle, CSGK keys)
--   * PhysicsData / PhysicalConfigData  (CSGPHS v0..v8, Zstd for v8)
--   * ChildData / ChildData2 / AssetData  (embedded RBXM / RBXMX detection)
--
-- Independent of geometry reconstruction and networking: it never creates
-- Instances and never throws on malformed or truncated input.

local Zstd = require(script.Parent.Parent.Binary.Zstd)
local ChunkReader = require(script.Parent.Parent.Binary.ChunkReader)

local CsgInspector = {}

-- Repeating 31-byte XOR obfuscation cycle used by CSGMDL v2/v4 payloads.
CsgInspector.XOR_KEY = table.freeze({
	0x56, 0x2E, 0x6E, 0x58, 0x31, 0x20, 0x30, 0x04,
	0x34, 0x69, 0x0C, 0x77, 0x0C, 0x01, 0x5E, 0x00,
	0x1A, 0x60, 0x37, 0x69, 0x1D, 0x52, 0x2B, 0x07,
	0x4F, 0x24, 0x59, 0x65, 0x53, 0x04, 0x7A,
})
local XOR_LEN = #CsgInspector.XOR_KEY
local XOR_BUF = buffer.create(XOR_LEN)
for i = 1, XOR_LEN do
	buffer.writeu8(XOR_BUF, i - 1, CsgInspector.XOR_KEY[i])
end

local ZSTD_MAGIC = "\x28\xB5\x2F\xFD"

local function readU16LE(s: string, offset: number): number?
	if offset + 1 > #s then
		return nil
	end
	local b1, b2 = string.byte(s, offset, offset + 1)
	return b1 + b2 * 256
end

local function readU32LE(s: string, offset: number): number?
	if offset + 3 > #s then
		return nil
	end
	local b1, b2, b3, b4 = string.byte(s, offset, offset + 3)
	return b1 + b2 * 256 + b3 * 65536 + b4 * 16777216
end

-- Applies the repeating 31-byte XOR cycle in place on a buffer. When `maxBytes`
-- is supplied, only the prefix is copied and decoded.
function CsgInspector.xorDecode(data: string, maxBytes: number?): string
	local src = (maxBytes and maxBytes < #data) and string.sub(data, 1, maxBytes) or data
	local len = #src
	if len == 0 then
		return ""
	end
	local buf = buffer.fromstring(src)
	local ki = 0
	for i = 0, len - 1 do
		buffer.writeu8(buf, i, bit32.bxor(buffer.readu8(buf, i), buffer.readu8(XOR_BUF, ki)))
		ki += 1
		if ki == XOR_LEN then
			ki = 0
		end
	end
	return buffer.tostring(buf)
end

-- Classifies a MeshData / MeshData2 payload.
-- Returns a descriptor table with `Kind`:
--   "Empty" | "CSGMDL" | "CSGK" | "Unknown"
function CsgInspector.inspectMesh(data: any, maxSize: number?)
	if type(data) ~= "string" or #data == 0 then
		return { Kind = "Empty", Size = 0 }
	end
	local size = #data
	if maxSize and size > maxSize then
		return { Kind = "TooLarge", Size = size, Error = ("mesh payload exceeds limit (%d > %d)"):format(size, maxSize) }
	end
	if string.sub(data, 1, 4) == "CSGK" then
		return { Kind = "CSGK", Size = size, Key = string.sub(data, 5) }
	end

	local header = data
	local obfuscated = false
	if string.sub(data, 1, 6) == "CSGMDL" then
		header = string.sub(data, 1, 64)
	elseif size >= 10 then
		local decodedHead = CsgInspector.xorDecode(data, 64)
		if string.sub(decodedHead, 1, 6) == "CSGMDL" then
			header = decodedHead
			obfuscated = true
		end
	end

	if string.sub(header, 1, 6) == "CSGMDL" then
		local version = readU32LE(header, 7)
		local info = {
			Kind = "CSGMDL",
			Version = version,
			Obfuscated = obfuscated,
			Size = size,
			Supported = (version == 2 or version == 4 or version == 8),
		}
		if version == 2 or version == 4 then
			-- Legacy CSGMDL2/v4 layout stores vertex data after a header with
			-- 84-byte vertex records; validate count bounds conservatively.
			info.BodyFormat = "Legacy"
			info.VertexStride = 84
			if size < 10 then
				info.Error = "truncated CSGMDL header"
			end
		elseif version == 8 then
			-- CSGMDL8 uses a different body layout; never assume legacy XOR body.
			info.BodyFormat = "CSGMDL8"
		else
			info.BodyFormat = "Unknown"
			info.Error = "unsupported CSGMDL version " .. tostring(version)
		end
		return info
	end

	return { Kind = "Unknown", Size = size }
end

-- Classifies a PhysicsData / PhysicalConfigData payload.
-- Returns a descriptor table with `Kind`:
--   "Empty" | "CSGPHS" | "TooLarge" | "Unknown"
-- Set `decompress = true` to run Zstd decompression on CSGPHS8 payloads; by
-- default only the header and Zstd frame offset are validated.
function CsgInspector.inspectPhysics(data: any, maxSize: number?, decompress: boolean?)
	if type(data) ~= "string" or #data == 0 then
		return { Kind = "Empty", Size = 0 }
	end
	local size = #data
	if maxSize and size > maxSize then
		return { Kind = "TooLarge", Size = size, Error = ("physics payload exceeds limit (%d > %d)"):format(size, maxSize) }
	end
	if string.sub(data, 1, 6) == "CSGPHS" then
		local version = readU32LE(data, 7)
		local info = {
			Kind = "CSGPHS",
			Version = version,
			Size = size,
			Supported = (version == 0 or version == 3 or version == 5 or version == 6 or version == 7 or version == 8),
		}
		if version == 0 and string.sub(data, 11, 15) == "BLOCK" then
			info.Block = true
		elseif version == 8 then
			-- Real Studio CSGPHS8 layout: "CSGPHS" + u32(8) + u16(flags) + zstd frame.
			info.Flags = readU16LE(data, 11)
			local frameStart = string.find(data, ZSTD_MAGIC, 11, true)
			if frameStart then
				info.Compression = "zstd"
				info.FrameOffset = frameStart
				if decompress then
					local frame = string.sub(data, frameStart)
					local maxDec = maxSize or (32 * 1024 * 1024)
					local decoded, err = Zstd.decompress(frame, maxDec)
					if decoded ~= nil then
						info.DecompressedSize = #decoded
					else
						info.Error = "CSGPHS8 zstd decompress failed: " .. tostring(err)
					end
				end
			else
				info.Compression = "unknown"
			end
		elseif not info.Supported then
			info.Error = "unsupported CSGPHS version " .. tostring(version)
		end
		return info
	end
	return { Kind = "Unknown", Size = size }
end

-- Classifies a ChildData / ChildData2 / AssetData payload.
function CsgInspector.inspectChildData(data: any, maxSize: number?)
	if type(data) ~= "string" or #data == 0 then
		return { Kind = "Empty", Size = 0 }
	end
	local size = #data
	if maxSize and size > maxSize then
		return { Kind = "TooLarge", Size = size, Error = ("child payload exceeds limit (%d > %d)"):format(size, maxSize) }
	end
	if ChunkReader.hasMagic(data) then
		return { Kind = "RBXM", Format = "binary", Size = size }
	end
	local trimmed = string.match(data, "^%s*(.-)%s*$") or data
	if string.sub(trimmed, 1, 7) == "<roblox" then
		return { Kind = "RBXMX", Format = "xml", Size = size }
	end
	return { Kind = "Unknown", Size = size }
end

-- Classifies every candidate in deterministic priority order, returning
-- header-recognized candidates (to parse & validate in order) plus inspection
-- records for all candidates checked (including Empty, TooLarge, Unknown).
function CsgInspector.collectChildCandidates(candidates, maxSize: number?)
	local inspected = {}
	local valid = {}
	for _, candidate in ipairs(candidates) do
		local info = CsgInspector.inspectChildData(candidate.Data, maxSize)
		info.Name = candidate.Name
		table.insert(inspected, info)
		if info.Kind == "RBXM" or info.Kind == "RBXMX" then
			table.insert(valid, {
				Name = candidate.Name,
				Data = candidate.Data,
				Format = info.Format,
				Info = info,
			})
		end
	end
	return valid, inspected
end

-- Deterministically picks the first header-recognized payload from `candidates`
-- (each `{ Name = string, Data = string }`). Returns selected entry (or nil)
-- plus an array of inspection records for every candidate checked.
function CsgInspector.selectChildPayload(candidates, maxSize: number?)
	local valid, inspected = CsgInspector.collectChildCandidates(candidates, maxSize)
	return valid[1], inspected
end

-- Extracts a numeric asset id (or nil) from a Content descriptor or URI string.
function CsgInspector.parseAssetId(value): (number?, string?)
	local uri = nil
	if type(value) == "string" then
		uri = value
	elseif type(value) == "table" and value.Descriptor and value.Descriptor.Kind == "Uri" then
		uri = value.Descriptor.Uri
	elseif type(value) == "table" and type(value.Uri) == "string" then
		uri = value.Uri
	end
	if uri == nil or uri == "" or uri == "null" then
		return nil, nil
	end
	local idStr = string.match(uri, "rbxassetid://(%d+)")
		or string.match(uri, "[?&]id=(%d+)")
		or string.match(uri, "^(%d+)$")
	if idStr then
		return tonumber(idStr), uri
	end
	return nil, uri
end

return CsgInspector
