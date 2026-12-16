--!nonstrict
--[[
	vLoader benchmark, run under Lune by tools/bench-lune.py.

	Mirrors the stages of Animare²'s benchmarks/run.luau and benchmarks/memory.luau
	on the same engine (Lune's rbx-dom objects), the same generated inputs and the
	same method (os.clock wall time, min and median over the iterations; retained
	heap measured after letting the collector settle), so the numbers can be put
	side by side. It is not a Roblox Studio measurement.
]]

local roblox = __luneRequire("@lune/roblox")
local fs = __luneRequire("@lune/fs")
local process = __luneRequire("@lune/process")
local serde = __luneRequire("@lune/serde")

-- vLoader expects the Roblox globals; Lune's roblox library provides them.
Axes, BrickColor, CFrame, Color3 = roblox.Axes, roblox.BrickColor, roblox.CFrame, roblox.Color3
ColorSequence, ColorSequenceKeypoint, Content, Enum = roblox.ColorSequence, roblox.ColorSequenceKeypoint, roblox.Content, roblox.Enum
Faces, Font, Instance, NumberRange = roblox.Faces, roblox.Font, roblox.Instance, roblox.NumberRange
NumberSequence, NumberSequenceKeypoint, PhysicalProperties = roblox.NumberSequence, roblox.NumberSequenceKeypoint, roblox.PhysicalProperties
Ray, Rect, UDim, UDim2 = roblox.Ray, roblox.Rect, roblox.UDim, roblox.UDim2
Vector2, Vector2int16, Vector3, Vector3int16 = roblox.Vector2, roblox.Vector2int16, roblox.Vector3, roblox.Vector3int16
game = roblox.Instance.new("DataModel")

local vLoader = require(script.Parent.Parent.vLoader)

local args = {}
for _, arg in process.args do
	local key, value = string.match(arg, "^(%w+)=(.*)$")
	if key then args[key] = value end
end
local quick = args.quick == "1"
local ITERATIONS = if quick then 3 else 15
local only = {}
for prefix in string.gmatch(args.only or "", "[^,]+") do table.insert(only, prefix) end
local function selected(name)
	if #only == 0 then return true end
	for _, prefix in only do
		if string.sub(name, 1, #prefix) == prefix then return true end
	end
	return false
end

local results = {}
local function measure(name, iterations, fn)
	if not selected(name) then return nil end
	local samples = {}
	for _ = 1, iterations do
		local start = os.clock()
		fn()
		table.insert(samples, os.clock() - start)
	end
	table.sort(samples)
	local stat = { name = name, min = samples[1], median = samples[(#samples + 1) // 2], iterations = iterations }
	table.insert(results, stat)
	print(string.format("%-46s min %9.3f ms   median %9.3f ms   (n=%d)", name, stat.min * 1000, stat.median * 1000, iterations))
	return stat
end

-- The same generated model as Animare²'s benchmark: 100 folders x 50 parts (each with a
-- StringValue child) plus a ModuleScript per folder = 10,201 instances.
local function buildLarge(folders, perFolder)
	local model = roblox.Instance.new("Model")
	model.Name = "Large"
	for f = 1, folders do
		local folder = roblox.Instance.new("Folder")
		folder.Name = `Folder{f}`
		for p = 1, perFolder do
			local part = roblox.Instance.new("Part")
			part.Name = `Part{p}`
			part.Size = roblox.Vector3.new(p % 7 + 1, 1, 2)
			part.CFrame = roblox.CFrame.new(f, p, 0) * roblox.CFrame.Angles(0.1 * p, 0.2, 0)
			part.Color = roblox.Color3.fromRGB(p % 255, f % 255, 128)
			part.Anchored = true
			part:SetAttribute("Index", p)
			part.Parent = folder
			local value = roblox.Instance.new("StringValue")
			value.Name = "Label"
			value.Value = `folder {f} part {p}`
			value.Parent = part
		end
		local script = roblox.Instance.new("ModuleScript")
		script.Name = "Module"
		script.Source = `return \{ folder = {f} \}`
		script.Parent = folder
		folder.Parent = model
	end
	return model
end

local inputs = {}
if args.animare and args.animare ~= "" then
	table.insert(inputs, {
		name = "demo",
		binary = fs.readFile(args.animare .. "/tests/fixtures/demo/demo.rbxm"),
		xml = fs.readFile(args.animare .. "/tests/fixtures/demo/demo.rbxmx"),
	})
end
do
	local large = buildLarge(100, 50)
	table.insert(inputs, { name = "large-10k", binary = roblox.serializeModel({ large }), xml = roblox.serializeModel({ large }, true) })
end

print(`vLoader {vLoader.getVersion()} benchmarks ({if quick then "quick" else "full"}, {ITERATIONS} iterations)`)
print(`Lune {process.os}/{process.arch}`)

-- Visits every property of every item (what an eager decoder has already done).
local function touchAll(items)
	local stackItems, top, touched = {}, 0, 0
	for i = #items, 1, -1 do top += 1; stackItems[top] = items[i] end
	while top > 0 do
		local item = stackItems[top]
		stackItems[top] = nil
		top -= 1
		for _, property in item.Properties do
			local _ = property.Value or property.Text
			touched += 1
		end
		for i = #item.Children, 1, -1 do top += 1; stackItems[top] = item.Children[i] end
	end
	return touched
end

local sizes = {}
for _, input in inputs do
	local parsed = vLoader.parseBinary(input.binary)
	local count = 0
	local function walk(list) for _, item in list do count += 1; walk(item.Children) end end
	walk(parsed.Items)
	sizes[input.name] = { instances = count, properties = touchAll(parsed.Items), binaryBytes = #input.binary, xmlBytes = #input.xml }
	print(`input {input.name}: {count} instances, {sizes[input.name].properties} property values, binary {#input.binary} B, xml {#input.xml} B`)
end

print("\n-- parsing (engine-independent)")
for _, input in inputs do
	local n = if input.name == "demo" then ITERATIONS * 20 else ITERATIONS
	measure(`parse.binary {input.name}`, n, function() return vLoader.parseBinary(input.binary) end)
	measure(`parse.binary+touch {input.name}`, n, function() touchAll(vLoader.parseBinary(input.binary).Items) end)
	measure(`parse.xml {input.name}`, n, function() return vLoader.parseXML(input.xml) end)
	measure(`validate.xml {input.name} (decodes every value)`, n, function() return vLoader.validate(input.xml) end)
	measure(`validate.binary {input.name}`, n, function() return vLoader.validate(input.binary) end)
end

print("\n-- Zstandard chunks")
do
	local large = inputs[#inputs]
	local Compression = require(script.Parent.Parent.vLoader.Binary.Compression)
	local data = large.binary
	local input = buffer.fromstring(data)
	local parts = { string.sub(data, 1, 32) }
	local pos = 32
	while pos < #data do
		local name = string.sub(data, pos + 1, pos + 4)
		local compressed, uncompressed = buffer.readu32(input, pos + 4), buffer.readu32(input, pos + 8)
		pos += 16
		local payload = if compressed == 0 then string.sub(data, pos + 1, pos + uncompressed)
			else buffer.tostring(Compression.lz4(input, pos, compressed, uncompressed))
		pos += if compressed == 0 then uncompressed else compressed
		if name == "END\0" then
			table.insert(parts, string.pack("<c4I4I4I4", name, 0, uncompressed, 0) .. payload)
		else
			local frame = serde.compress("zstd", payload, 3)
			table.insert(parts, string.pack("<c4I4I4I4", name, #frame, uncompressed, 0) .. frame)
		end
	end
	local zstdData = table.concat(parts)
	local ok, err = pcall(vLoader.parseBinary, zstdData)
	if ok then
		sizes.zstdSupported = true
		measure("parse.binary large-10k (ZSTD chunks)", ITERATIONS, function() return vLoader.parseBinary(zstdData) end)
	else
		sizes.zstdSupported = false
		print("parse.binary large-10k (ZSTD chunks)            UNSUPPORTED: " .. string.gsub(tostring(err), "^.-%[vLoader%]", "[vLoader]"))
	end
end

print("\n-- instantiation (Lune rbx-dom objects, not the Roblox engine)")
for _, input in inputs do
	local n = if input.name == "demo" then ITERATIONS * 10 else math.max(3, ITERATIONS // 3)
	measure(`load.total.lune {input.name}`, n, function()
		local roots = vLoader.load(input.binary, { WaitInterval = 0 })
		local host = roblox.Instance.new("Folder")
		for _, root in roots do root.Parent = host end
		host:Destroy()
	end)
	measure(`load.total.lune {input.name} (from xml)`, n, function()
		local roots = vLoader.load(input.xml, { WaitInterval = 0 })
		local host = roblox.Instance.new("Folder")
		for _, root in roots do root.Parent = host end
		host:Destroy()
	end)
end

print("\n-- what the load produced (large-10k)")
if selected("load") then
	local roots, report = vLoader.load(inputs[#inputs].binary, { WaitInterval = 0 })
	local s = report.Statistics
	print(string.format("  (from binary) roots=%d created=%d assigned=%d skipped=%d failed=%d errors=%d warnings=%d unsupported=%d success=%s",
		#roots, s.InstancesCreated, s.PropertiesAssigned, s.PropertiesSkipped, s.PropertiesFailed, #report.Errors, #report.Warnings, #report.UnsupportedTypes, tostring(report.Success)))
	for i = 1, math.min(3, #report.Errors) do print("  error: " .. report.Errors[i].Category .. " " .. string.sub(report.Errors[i].Message, 1, 110)) end
	for i = 1, math.min(3, #report.Warnings) do print("  warning: " .. report.Warnings[i].Category .. " " .. string.sub(report.Warnings[i].Message, 1, 110)) end
	local rootsXml, reportXml = vLoader.load(inputs[#inputs].xml, { WaitInterval = 0 })
	print(string.format("  (from xml)    roots=%d created=%d assigned=%d errors=%d warnings=%d", #rootsXml, reportXml.Statistics.InstancesCreated, reportXml.Statistics.PropertiesAssigned, #reportXml.Errors, #reportXml.Warnings))
end

-- Retained heap, measured like Animare²'s benchmarks/memory.luau: let the incremental
-- collector settle before and after, take the median of several repeats.
print("\n-- retained memory (large-10k)")
if selected("memory") then
	local REPEATS = if quick then 3 else 7
	local function settle()
		local lowest, still, rounds = math.huge, 0, 0
		while still < 20 and rounds < 600 do
			rounds += 1
			for _ = 1, 1000 do
				local garbage = table.create(2048, 0)
				garbage[1] = 1
			end
			local now = collectgarbage("count")
			if now < lowest - 64 then lowest = now; still = 0 else lowest = math.min(lowest, now); still += 1 end
		end
		return lowest
	end
	local function retained(make)
		local samples = {}
		for _ = 1, REPEATS do
			local before = settle()
			local keep = make()
			local after = settle()
			table.insert(samples, (after - before) * 1024)
			keep = nil
			local _ = keep
		end
		table.sort(samples)
		return samples[(#samples + 1) // 2]
	end
	local large = inputs[#inputs]
	local instances, properties = sizes[large.name].instances, sizes[large.name].properties
	local function report(label, bytes)
		print(string.format("  %-44s %6.2f MB  (%5d B/instance, %4d B/property)", label, bytes / 1048576, bytes / instances, bytes / properties))
		results[#results + 1] = { name = "memory " .. label, bytes = bytes, perInstance = bytes / instances }
	end
	report("parseBinary result", retained(function() return vLoader.parseBinary(large.binary) end))
	report("parseBinary result, every property touched", retained(function()
		local parsed = vLoader.parseBinary(large.binary)
		for _, item in parsed.Items do touchAll({ item }) end
		return parsed
	end))
	report("parseXML result (the full XML tree)", retained(function() return vLoader.parseXML(large.xml) end))
	-- what load() and validate() hold for RBXMX: the normalized document the scanner builds
	local Scanner = require(script.Parent.Parent.vLoader.XML.Scanner)
	report("RBXMX normalized document (load/validate)", retained(function() return Scanner.read(large.xml) end))
end

if args.out and args.out ~= "" then
	fs.writeFile(args.out, serde.encode("json", { vloader = vLoader.getVersion(), runtime = `lune {process.os}/{process.arch}`, iterations = ITERATIONS, inputs = sizes, results = results }, true))
	print("\nwrote " .. args.out)
end
