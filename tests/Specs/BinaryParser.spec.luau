--!nonstrict
local T = require(script.Parent.Parent.Framework)
local Lib = require(script.Parent.Parent.Helpers.Lib)
local B = Lib.B
local describe, it, expect = T.describe, T.it, T.expect

local function read(data, limits)
	return Lib.BinaryDocument.read(data, Lib.limits(limits))
end

-- Reads a file that must be valid.
local function readOk(data, limits)
	local model, err = read(data, limits)
	if not model then
		error({ AssertionFailure = true, Message = "expected a valid file but got: " .. tostring(err) }, 0)
	end
	return model
end

-- Reads a file that must be rejected; returns message, category.
local function fatal(data, limits)
	local model, err, category = read(data, limits)
	if model then
		error({ AssertionFailure = true, Message = "expected the file to be rejected" }, 0)
	end
	return err, category
end

local function issues(model, category)
	local list = {}
	for _, issue in ipairs(model.Issues) do
		if issue.Category == category then
			table.insert(list, issue)
		end
	end
	return list
end

local function propertyOf(item, name)
	for _, record in ipairs(item.Properties) do
		if record.Name == name then
			return record
		end
	end
end

local function folders(count, parents)
	local referents = {}
	for i = 1, count do referents[i] = i - 1 end
	return B.file({ classes = { { 0, "Folder", referents } }, parents = parents })
end

describe("RBXM binary parser", function()
	describe("valid files", function()
		it("reads a minimal model", function()
			local model = readOk(folders(1, { { 0, -1 } }))
			expect(model.Format):toBe("binary")
			expect(model.Version):toBe("0")
			expect(#model.Items):toBe(1)
			expect(model.Items[1].Class):toBe("Folder")
			expect(model.Items[1].Referent):toBe("RBX0")
			expect(#model.Items[1].Children):toBe(0)
			expect(model.Header.ClassCount):toBe(1)
			expect(model.Header.InstanceCount):toBe(1)
			expect(#model.Issues):toBe(0)
		end)

		it("reads multiple classes and several instances of one class", function()
			local data = B.file({
				classes = { { 0, "Folder", { 0, 1 } }, { 1, "Part", { 2, 3, 4 } } },
				parents = { { 0, -1 }, { 1, 0 }, { 2, 1 }, { 3, 1 }, { 4, -1 } },
			})
			local model = readOk(data)
			expect(#model.Items):toBe(2)
			expect(model.Items[1].Class):toBe("Folder")
			expect(model.Items[1].Children[1].Class):toBe("Folder")
			expect(#model.Items[1].Children[1].Children):toBe(2)
			expect(model.Items[1].Children[1].Children[1].Class):toBe("Part")
			expect(model.Items[2].Class):toBe("Part")
			expect(model.ItemCount):toBe(5)
		end)

		it("keeps root and sibling order from PRNT", function()
			local model = readOk(folders(5, { { 3, -1 }, { 0, -1 }, { 4, 3 }, { 1, 3 }, { 2, 0 } }))
			expect(model.Items[1].Referent):toBe("RBX3")
			expect(model.Items[2].Referent):toBe("RBX0")
			expect(model.Items[1].Children[1].Referent):toBe("RBX4")
			expect(model.Items[1].Children[2].Referent):toBe("RBX1")
		end)

		it("reads several properties of several types", function()
			local data = B.file({
				classes = { { 0, "Part", { 0, 1 } } },
				props = {
					{ 0, "Name", 0x01, B.strings({ "Alpha", "Beta" }) },
					{ 0, "Anchored", 0x02, B.bools({ true, false }) },
					{ 0, "Transparency", 0x04, B.interleaveF32({ 0.5, 0.25 }) },
					{ 0, "Size", 0x0E, B.vector3s({ { 1, 2, 3 }, { 4, 5, 6 } }) },
					{ 0, "Value", 0x03, B.interleaveI32({ -7, 12345 }) },
				},
				parents = { { 0, -1 }, { 1, -1 } },
			})
			local model = readOk(data)
			local a, b = model.Items[1], model.Items[2]
			expect(propertyOf(a, "Name").Value):toBe("Alpha")
			expect(propertyOf(b, "Name").Value):toBe("Beta")
			expect(propertyOf(a, "Anchored").Value):toBe(true)
			expect(propertyOf(b, "Anchored").Value):toBe(false)
			expect(propertyOf(a, "Transparency").Value):toBe(0.5)
			expect(propertyOf(b, "Size").Value):toBe(Vector3.new(4, 5, 6))
			expect(propertyOf(a, "Value").Value):toBe(-7)
			expect(propertyOf(b, "Value").Value):toBe(12345)
			expect(propertyOf(a, "Size").Type):toBe("Vector3")
			expect(propertyOf(a, "Size").TypeId):toBe(0x0E)
		end)

		it("reads instances that have no properties, and empty strings", function()
			local data = B.file({
				classes = { { 0, "Folder", { 0, 1 } } },
				props = { { 0, "Name", 0x01, B.strings({ "", "named" }) } },
				parents = { { 0, -1 }, { 1, -1 } },
			})
			local model = readOk(data)
			expect(propertyOf(model.Items[1], "Name").Value):toBe("")
			expect(propertyOf(model.Items[1], "Name").Empty):toBe(true)
			expect(propertyOf(model.Items[2], "Name").Empty):toBeNil()
			expect(#readOk(folders(2, { { 0, -1 }, { 1, -1 } })).Items[1].Properties):toBe(0)
		end)

		it("reads an empty model", function()
			local model = readOk(B.file({ classes = {}, parents = {} }))
			expect(#model.Items):toBe(0)
		end)

		it("exposes META entries", function()
			local model = readOk(B.file({
				meta = { { "ExplicitAutoJoints", "true" }, { "Other", "x" } },
				classes = { { 0, "Folder", { 0 } } }, parents = { { 0, -1 } },
			}))
			expect(model.Metadata):toEqual({ { Key = "ExplicitAutoJoints", Value = "true" }, { Key = "Other", Value = "x" } })
		end)

		it("reads uncompressed and LZ4-compressed chunks identically", function()
			local spec = {
				classes = { { 0, "Part", { 0, 1 } } },
				props = { { 0, "Name", 0x01, B.strings({ "one", "two" }) } },
				parents = { { 0, -1 }, { 1, 0 } },
			}
			local plain = readOk(B.file(spec))
			spec.compress = true
			local compressed = readOk(B.file(spec))
			expect(compressed.Items[1].Properties[1].Value):toBe("one")
			expect(compressed.Items[1].Children[1].Properties[1].Value):toBe("two")
			expect(compressed.Chunks[1].Compression):toBe("lz4")
			expect(plain.Chunks[1].Compression):toBe("none")
			expect(compressed.ItemCount):toBe(plain.ItemCount)
		end)

		it("reads a file that mixes compressed and uncompressed chunks", function()
			local data = B.header(1, 1)
				.. B.chunk("INST", B.inst(0, "Folder", { 0 }), { Compress = "lz4" })
				.. B.chunk("PROP", B.prop(0, "Name", 0x01, B.strings({ "mixed" })))
				.. B.chunk("PRNT", B.prnt({ 0 }, { -1 }), { Compress = "lz4" })
				.. B.endChunk()
			expect(propertyOf(readOk(data).Items[1], "Name").Value):toBe("mixed")
		end)

		it("reads SharedStrings and does not need them to precede PROP chunks", function()
			local data = B.header(1, 1)
				.. B.chunk("INST", B.inst(0, "StringValue", { 0 }))
				.. B.chunk("PROP", B.prop(0, "Value", 0x1C, B.interleaveU32({ 1 })))
				.. B.chunk("SSTR", B.sstr({ "zero", "one" }))
				.. B.chunk("PRNT", B.prnt({ 0 }, { -1 }))
				.. B.endChunk()
			local model = readOk(data)
			expect(model.SharedStrings.Values):toEqual({ ["0"] = "zero", ["1"] = "one" })
			local roots = Lib.vLoader.loadBinary(data)
			expect(roots[1].Value):toBe("one")
		end)

		it("skips an unknown chunk with a warning and keeps the rest", function()
			local data = B.file({
				classes = { { 0, "Folder", { 0 } } },
				extra = { { "ZZZZ", "mystery" } },
				parents = { { 0, -1 } },
			})
			local model = readOk(data)
			expect(#model.Items):toBe(1)
			local found = issues(model, "UnsupportedChunk")
			expect(#found):toBe(1)
			expect(found[1].Severity):toBe("Warning")
			expect(found[1].Message):toContain("ZZZZ")
			expect(model.UnknownChunks):toEqual({ "ZZZZ" })
		end)

		it("describes a SIGN chunk as ignored", function()
			local model = readOk(B.file({ classes = { { 0, "Folder", { 0 } } }, extra = { { "SIGN", "sig" } }, parents = { { 0, -1 } } }))
			expect(issues(model, "UnsupportedChunk")[1].Message):toContain("SIGN")
		end)

		it("records an unknown property type on the property, without guessing a value", function()
			local data = B.file({
				classes = { { 0, "Folder", { 0 } } },
				props = { { 0, "Mystery", 0x7F, "\1\2\3" } },
				parents = { { 0, -1 } },
			})
			local record = propertyOf(readOk(data).Items[1], "Mystery")
			expect(record.Value):toBeNil()
			expect(record.Unsupported):toContain("unknown binary property type 0x7F")
			expect(record.Type):toBe("0x7F")
		end)

		it("flags an instance whose class is a service (object format 1)", function()
			local data = B.file({ classes = { { 0, "Lighting", { 0 }, true } }, parents = { { 0, -1 } } })
			expect(readOk(data).Items[1].IsService):toBe(true)
		end)

		it("accepts a zero service marker like Studio writes", function()
			local data = B.header(1, 1)
				.. B.chunk("INST", B.u32(0) .. B.string("Lighting") .. "\1" .. B.u32(1) .. B.referents({ 0 }) .. "\0")
				.. B.chunk("PRNT", B.prnt({ 0 }, { -1 }))
				.. B.endChunk()
			expect(#readOk(data).Issues):toBe(0)
		end)
	end)

	describe("references", function()
		local function refFile()
			return B.file({
				classes = { { 0, "ObjectValue", { 0, 1, 2 } } },
				props = { { 0, "Value", 0x13, B.referents({ 1, -1, 0 }) } },
				parents = { { 0, -1 }, { 1, -1 }, { 2, -1 } },
			})
		end

		it("decodes referent properties into reference markers (forward, null and backward)", function()
			local model = readOk(refFile())
			local TypeRegistry = Lib.vLoader.TypeRegistry
			local function ref(index)
				local record = propertyOf(model.Items[index], "Value")
				expect(TypeRegistry.markerOf(record.Value)):toBe("Reference")
				return record.Value.Referent
			end
			expect(ref(1)):toBe("RBX1")
			expect(ref(2)):toBe("null")
			expect(ref(3)):toBe("RBX0")
		end)

		it("resolves forward and backward references through the shared ReferenceResolver", function()
			local roots, report = Lib.vLoader.loadBinary(refFile())
			expect(roots[1].Value == roots[2]):toBe(true)
			expect(roots[2].Value == nil):toBe(true)
			expect(roots[3].Value == roots[1]):toBe(true)
			expect(report.Success):toBe(true)
		end)

		it("reports a reference to a referent that does not exist when references are resolved", function()
			local data = B.file({
				classes = { { 0, "ObjectValue", { 0 } } },
				props = { { 0, "Value", 0x13, B.referents({ 99 }) } },
				parents = { { 0, -1 } },
			})
			local _, report = Lib.vLoader.loadBinary(data)
			expect(report.Success):toBe(false)
			expect(report.Errors[1].Category):toBe("UnresolvedReference")
		end)
	end)

	describe("hierarchy problems", function()
		it("reports a PRNT entry for an unknown child and ignores it", function()
			local model = readOk(folders(2, { { 0, -1 }, { 9, 0 }, { 1, 0 } }))
			expect(#issues(model, "InvalidReferent")):toBe(1)
			expect(#model.Items[1].Children):toBe(1)
		end)

		it("reports an unknown parent and treats the child as a root", function()
			local model = readOk(folders(2, { { 0, -1 }, { 1, 77 } }))
			expect(#issues(model, "MissingParent")):toBe(1)
			expect(#model.Items):toBe(2)
		end)

		it("reports an instance with no PRNT entry and treats it as a root", function()
			local model = readOk(folders(3, { { 0, -1 }, { 1, 0 } }))
			local missing = issues(model, "MissingParent")
			expect(#missing):toBe(1)
			expect(missing[1].Message):toContain("RBX2")
			expect(#model.Items):toBe(2)
		end)

		it("reports a missing PRNT chunk once and makes every instance a root", function()
			local model = readOk(folders(3, nil))
			expect(#issues(model, "MissingChunk")):toBe(1)
			expect(#model.Items):toBe(3)
		end)

		it("reports a second parent for the same instance (last wins)", function()
			local model = readOk(folders(3, { { 0, -1 }, { 1, -1 }, { 2, 0 }, { 2, 1 } }))
			expect(#issues(model, "DuplicateParent")):toBe(1)
			expect(#model.Items[1].Children):toBe(0)
			expect(#model.Items[2].Children):toBe(1)
		end)

		it("detects a parent cycle without looping and does not load its members", function()
			local model = readOk(folders(3, { { 0, -1 }, { 1, 2 }, { 2, 1 } }))
			local cycles = issues(model, "HierarchyCycle")
			expect(#cycles):toBe(1)
			expect(cycles[1].Message):toContain("2 instance(s)")
			expect(#model.Items):toBe(1)
		end)

		it("detects an instance that is its own parent", function()
			local model = readOk(folders(2, { { 0, -1 }, { 1, 1 } }))
			expect(#issues(model, "HierarchyCycle")):toBe(1)
		end)

		it("enforces the hierarchy depth limit", function()
			local parents = { { 0, -1 } }
			for i = 1, 5 do parents[#parents + 1] = { i, i - 1 } end
			local message, category = fatal(folders(6, parents), { MaxDepth = 3 })
			expect(category):toBe("LimitExceeded")
			expect(message):toContain("deeper than 3")
			readOk(folders(6, parents), { MaxDepth = 6 })
		end)

		it("handles a very deep hierarchy without exhausting the stack", function()
			local depth = 30000
			local parents = { { 0, -1 } }
			for i = 1, depth - 1 do parents[#parents + 1] = { i, i - 1 } end
			local data = folders(depth, parents)
			local model = readOk(data, { MaxDepth = depth })
			local item, levels = model.Items[1], 1
			while item.Children[1] do
				item = item.Children[1]
				levels += 1
			end
			expect(levels):toBe(depth)
			local roots, report = Lib.vLoader.loadBinary(data, { Limits = { MaxDepth = depth }, WaitInterval = 0 })
			expect(#roots):toBe(1)
			expect(report.Statistics.InstancesCreated):toBe(depth)
			expect(#Lib.Document.describe(model.Items[1]).Children):toBe(1) -- iterative describe
		end)
	end)

	describe("malformed files", function()
		it("rejects empty and very short input", function()
			local _, category = fatal("")
			expect(category):toBe("InvalidHeader")
			expect(fatal("<roblox!")):toContain("too small")
			expect(fatal(string.rep("\0", 31))):toContain("too small")
		end)

		it("rejects a bad magic number", function()
			expect(fatal(string.rep("x", 40))):toContain("bad magic")
			expect(fatal(B.header(0, 0, { Magic = "<roblox " }) .. B.endChunk())):toContain("bad magic")
			expect(fatal('<roblox version="4"></roblox>' .. string.rep(" ", 20))):toContain("bad magic")
		end)

		it("rejects a bad signature", function()
			local message, category = fatal(B.header(0, 0, { Signature = "\137\255\13\10\26\11" }) .. B.endChunk())
			expect(category):toBe("InvalidHeader")
			expect(message):toContain("signature")
		end)

		it("rejects an unsupported version", function()
			local message, category = fatal(B.header(0, 0, { Version = 1 }) .. B.endChunk())
			expect(category):toBe("UnsupportedVersion")
			expect(message):toContain("version 1")
		end)

		it("rejects negative counts in the header", function()
			expect(fatal(B.header(-1, 0) .. B.endChunk())):toContain("negative class count")
			expect(fatal(B.header(0, -5) .. B.endChunk())):toContain("negative instance count")
		end)

		it("warns about non-zero reserved header bytes", function()
			local model = readOk(B.header(0, 0, { Reserved = "\0\0\0\0\0\0\0\1" }) .. B.endChunk())
			expect(model.Issues[1].Message):toContain("reserved")
		end)

		it("reports a header whose counts do not match the file", function()
			local data = B.file({ classes = { { 0, "Folder", { 0 } } }, parents = { { 0, -1 } }, header = { classCount = 2, instanceCount = 7 } })
			local model = readOk(data)
			expect(#issues(model, "HeaderMismatch")):toBe(2)
		end)

		it("rejects a file that ends before the END chunk", function()
			local data = B.header(1, 1) .. B.chunk("INST", B.inst(0, "Folder", { 0 }))
			local message, category = fatal(data)
			expect(category):toBe("Truncated")
			expect(message):toContain("END chunk")
		end)

		it("rejects a truncated chunk header", function()
			local data = B.header(0, 0) .. "INST\0\0"
			expect(fatal(data)):toContain("truncated chunk header")
		end)

		it("rejects a chunk that declares more data than the file holds", function()
			local data = B.header(0, 0) .. B.chunk("INST", "abc", { UncompressedLength = 5000 })
			local message, category = fatal(data)
			expect(category):toBe("InvalidChunk")
			expect(message):toContain("invalid length in chunk 'INST'")
		end)

		it("rejects a compressed chunk that declares more compressed bytes than remain", function()
			local data = B.header(0, 0) .. B.chunk("INST", "abc", { Compress = "lz4", CompressedLength = 9999 })
			local _, category = fatal(data)
			expect(category):toBe("InvalidChunk")
		end)

		it("rejects an END chunk with the wrong contents", function()
			local data = B.header(0, 0) .. B.chunk("END", "</roblax>")
			expect(fatal(data)):toContain("END chunk does not contain")
		end)

		it("rejects a compressed END chunk", function()
			local data = B.header(0, 0) .. B.chunk("END", "</roblox>", { Compress = "lz4" })
			expect(fatal(data)):toContain("must not be compressed")
		end)

		it("rejects a compressed chunk with a corrupt LZ4 payload", function()
			local bad = "\20a\0\0\16z" -- match offset 0
			local data = B.header(0, 0) .. B.chunk("INST", "0123456789", { Compress = "lz4", CompressedPayload = bad }) .. B.endChunk()
			local message, category = fatal(data)
			expect(category):toBe("Decompression")
			expect(message):toContain("chunk 'INST'")
		end)

		it("rejects a compressed chunk whose declared size is wrong", function()
			local payload = "hello"
			local data = B.header(0, 0) .. B.chunk("INST", payload, { Compress = "lz4", UncompressedLength = 99 }) .. B.endChunk()
			local _, category = fatal(data)
			expect(category):toBe("Decompression")
		end)

		it("rejects a Zstandard chunk whose frame is corrupt, as a decompression failure", function()
			local zstd = "\40\181\47\253" .. string.rep("\0", 12)
			local data = B.header(0, 0) .. B.chunk("INST", string.rep("x", 40), { CompressedPayload = zstd }) .. B.endChunk()
			local message, category = fatal(data)
			expect(category):toBe("Decompression")
			expect(message):toContain("chunk 'INST'")
		end)

		it("rejects a truncated INST chunk", function()
			local data = B.header(1, 1) .. B.chunk("INST", B.u32(0) .. B.string("Folder") .. "\0" .. B.u32(50)) .. B.endChunk()
			local message, category = fatal(data)
			expect(category):toBe("Truncated")
			expect(message):toContain("referents")
		end)

		it("rejects duplicate class IDs, duplicate referents and negative referents", function()
			local _, c1 = fatal(B.file({ classes = { { 0, "Folder", { 0 } }, { 0, "Part", { 1 } } }, parents = {} }))
			expect(c1):toBe("InvalidClassId")
			local m2, c2 = fatal(B.file({ classes = { { 0, "Folder", { 0 } }, { 1, "Part", { 0 } } }, parents = {} }))
			expect(c2):toBe("DuplicateReferent")
			expect(m2):toContain("referent 0")
			local _, c3 = fatal(B.file({ classes = { { 0, "Folder", { -4 } } }, parents = {} }))
			expect(c3):toBe("InvalidReferent")
		end)

		it("rejects an unsupported PRNT version", function()
			local data = B.header(1, 1) .. B.chunk("INST", B.inst(0, "Folder", { 0 })) .. B.chunk("PRNT", B.prnt({ 0 }, { -1 }, 1)) .. B.endChunk()
			local message, category = fatal(data)
			expect(category):toBe("UnsupportedVersion")
			expect(message):toContain("PRNT version 1")
		end)

		it("rejects a PRNT chunk whose entry count exceeds its data", function()
			local data = B.header(1, 1) .. B.chunk("INST", B.inst(0, "Folder", { 0 }))
				.. B.chunk("PRNT", "\0" .. B.u32(1000000) .. "abcd") .. B.endChunk()
			local message, category = fatal(data)
			expect(category):toBe("Truncated")
			expect(message):toContain("child referents")
		end)

		it("ignores a PROP chunk for an unknown class ID and reports it", function()
			local data = B.file({
				classes = { { 0, "Folder", { 0 } } },
				props = { { 5, "Name", 0x01, B.strings({ "x" }) } },
				parents = { { 0, -1 } },
			})
			local model = readOk(data)
			expect(#issues(model, "InvalidClassId")):toBe(1)
			expect(#model.Items[1].Properties):toBe(0)
		end)

		it("reports duplicate chunks and keeps the first", function()
			local model = readOk(B.file({
				classes = { { 0, "Folder", { 0 } } },
				props = { { 0, "Name", 0x01, B.strings({ "first" }) }, { 0, "Name", 0x01, B.strings({ "second" }) } },
				meta = { { "a", "1" } },
				extra = { { "META", B.meta({ { "b", "2" } }) } },
				parents = { { 0, -1 } },
			}))
			expect(#issues(model, "DuplicateProperty")):toBe(1)
			expect(#issues(model, "DuplicateChunk")):toBe(1)
			expect(propertyOf(model.Items[1], "Name").Value):toBe("first")
			expect(model.Metadata[1].Key):toBe("a")
		end)

		it("keeps the instance and marks the property when a PROP payload is truncated", function()
			local data = B.file({
				classes = { { 0, "IntValue", { 0, 1 } } },
				props = { { 0, "Value", 0x03, "\0\0\0" } }, -- needs 8 bytes
				parents = { { 0, -1 }, { 1, -1 } },
			})
			local model = readOk(data)
			local record = propertyOf(model.Items[1], "Value")
			expect(record.Value):toBeNil()
			expect(record.Error):toContain("malformed int payload")
			expect(record.Error):toContain("unexpected end of data")

			local roots, report = Lib.vLoader.loadBinary(data)
			expect(#roots):toBe(2)
			expect(#report.Errors):toBe(2)
			expect(report.Errors[1].Category):toBe("InvalidValue")
			expect(report.Errors[1].Property):toBe("Value")
		end)

		it("marks only the malformed values of a column", function()
			local data = B.file({
				classes = { { 0, "BoolValue", { 0, 1, 2 } } },
				props = { { 0, "Value", 0x02, "\1\7\0" } },
				parents = { { 0, -1 }, { 1, -1 }, { 2, -1 } },
			})
			local model = readOk(data)
			expect(propertyOf(model.Items[1], "Value").Value):toBe(true)
			expect(propertyOf(model.Items[2], "Value").Error):toContain("bool must be 0 or 1")
			expect(propertyOf(model.Items[3], "Value").Value):toBe(false)
		end)

		it("warns about trailing bytes in a chunk", function()
			local data = B.header(1, 1)
				.. B.chunk("INST", B.inst(0, "Folder", { 0 }) .. "junk")
				.. B.chunk("PRNT", B.prnt({ 0 }, { -1 }))
				.. B.endChunk()
			expect(#issues(readOk(data), "TrailingData")):toBe(1)
		end)

		it("warns about bytes after END", function()
			local data = folders(1, { { 0, -1 } }) .. "extra bytes"
			expect(#issues(readOk(data), "TrailingData")):toBe(1)
		end)

		it("ignores a malformed META chunk with an error issue", function()
			local data = B.file({ classes = { { 0, "Folder", { 0 } } }, extra = {}, parents = { { 0, -1 } } })
			local broken = B.header(1, 1) .. B.chunk("META", B.u32(5)) .. B.chunk("INST", B.inst(0, "Folder", { 0 }))
				.. B.chunk("PRNT", B.prnt({ 0 }, { -1 })) .. B.endChunk()
			local model = readOk(broken)
			expect(#issues(model, "MalformedChunk")):toBe(1)
			expect(#model.Items):toBe(1)
		end)
	end)

	describe("limits", function()
		local data = B.file({
			classes = { { 0, "Folder", { 0, 1, 2 } } },
			props = { { 0, "Name", 0x01, B.strings({ "aaa", "bbb", "ccc" }) } },
			parents = { { 0, -1 }, { 1, -1 }, { 2, -1 } },
		})

		it("rejects input larger than MaxInputSize", function()
			local message, category = fatal(data, { MaxInputSize = 100 })
			expect(category):toBe("LimitExceeded")
			expect(message):toContain("exceeds the limit")
		end)

		it("rejects too many instances, from the header and from INST chunks", function()
			expect(fatal(data, { MaxInstances = 2 })):toContain("instances")
			local lying = B.header(1, 2000000000) .. B.endChunk()
			expect(select(2, fatal(lying))):toBe("LimitExceeded")
		end)

		it("rejects too many chunks", function()
			expect(select(2, fatal(data, { MaxChunks = 2 }))):toBe("LimitExceeded")
		end)

		it("rejects too many property values", function()
			expect(fatal(data, { MaxProperties = 2 })):toContain("property values")
		end)

		it("rejects an over-long string", function()
			expect(select(2, fatal(data, { MaxStringSize = 2 }))):toBe("LimitExceeded")
		end)

		it("rejects a chunk that is too large after decompression", function()
			local compressed = B.file({ classes = { { 0, "Folder", { 0 } } }, parents = { { 0, -1 } }, compress = true })
			expect(fatal(compressed, { MaxChunkSize = 8 })):toContain("chunk size limit")
			expect(fatal(compressed, { MaxDecompressedSize = 20 })):toContain("in total after decompression")
		end)

		it("is not fooled by a declared size far larger than the data (decompression bomb)", function()
			local bomb = B.header(0, 0) .. B.chunk("INST", "x", { Compress = "lz4", UncompressedLength = 200000000 }) .. B.endChunk()
			local message, category = fatal(bomb, { MaxChunkSize = 1000000000, MaxDecompressedSize = 1000000000 })
			expect(category):toBe("Decompression")
			expect(message):toContain("implausible")
		end)

		it("validates the limits option itself", function()
			expect(function() Lib.Limits.resolve({ MaxDepht = 3 }) end):toThrow("unknown limit 'MaxDepht'")
			expect(function() Lib.Limits.resolve({ MaxDepth = -1 }) end):toThrow("must be a positive number")
			expect(function() Lib.Limits.resolve("x") end):toThrow("must be a table")
			expect(Lib.Limits.resolve({ MaxDepth = 5 }).MaxDepth):toBe(5)
			expect(Lib.Limits.resolve(nil).MaxDepth):toBe(Lib.Limits.Defaults.MaxDepth)
		end)
	end)

	describe("hostile input never causes an uncontrolled error", function()
		-- A controlled failure is a string starting with "[vLoader]"; anything
		-- else (an index-nil error, a raw table) would be a parser bug.
		local function assertControlled(data)
			local ok, err = pcall(Lib.vLoader.parseBinary, data)
			if not ok then
				if type(err) ~= "string" or string.sub(err, 1, 9) ~= "[vLoader]" then
					error({ AssertionFailure = true, Message = "uncontrolled failure: " .. tostring(err) }, 0)
				end
			end
			return ok
		end

		it("truncating real files at many offsets", function()
			for _, name in ipairs({ "three-nested-folders", "default-inserted-part", "sharedstring", "cframe-special-cases", "font" }) do
				local data = Lib.binaryFixture(name)
				local step = math.max(1, math.floor(#data / 150))
				for cut = 0, #data - 1, step do
					assertControlled(string.sub(data, 1, cut))
				end
				assertControlled(string.sub(data, 1, #data - 1))
			end
		end)

		it("flipping bytes of real files", function()
			local seed = 20240601
			local function nextRandom(n)
				seed = (seed * 1103515245 + 12345) % 2147483648
				return seed % n + 1
			end
			for _, name in ipairs({ "three-nested-folders", "default-inserted-part", "ref-adjacent", "three-uigradients", "font", "faces" }) do
				local original = Lib.binaryFixture(name)
				for _ = 1, 120 do
					local copy = buffer.fromstring(original)
					for _ = 1, nextRandom(4) do
						buffer.writeu8(copy, nextRandom(#original) - 1, nextRandom(256) - 1)
					end
					assertControlled(buffer.tostring(copy))
				end
			end
		end)

		it("random garbage with a valid header", function()
			local seed = 7
			for _ = 1, 150 do
				local parts = { B.header(3, 3) }
				for _ = 1, 40 do
					seed = (seed * 1103515245 + 12345) % 2147483648
					table.insert(parts, string.char(seed % 256))
				end
				assertControlled(table.concat(parts))
			end
		end)
	end)
end)
