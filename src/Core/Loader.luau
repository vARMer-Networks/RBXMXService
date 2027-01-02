--!nonstrict
-- Coordinates a load: creates the Context, reads the input into a normalized
-- document (RBXMX or RBXM - the loader does not care which), runs the
-- reconstruction pipeline (build tree -> resolve references) and returns
-- instances + report.

local Context = require(script.Parent.Context)
local CsgReconstructor = require(script.Parent.CsgReconstructor)
local Document = require(script.Parent.Document)
local InstanceFactory = require(script.Parent.InstanceFactory)
local PropertyAssigner = require(script.Parent.PropertyAssigner)
local ReferenceResolver = require(script.Parent.ReferenceResolver)
local PropertyMap = require(script.Parent.Parent.Properties.PropertyMap)
local PropertyParser = require(script.Parent.Parent.Serialization.PropertyParser)

local Loader = {}

local function maybeYield(ctx)
	local interval = ctx.Options.WaitInterval
	if interval and interval > 0 and ctx.InstanceCount % interval == 0 then
		if task and task.wait then
			task.wait()
		end
	end
end

-- Name of the instance as stored in the file, so every diagnostic can cite it.
local function nameOf(item): string?
	for _, record in ipairs(item.Properties) do
		if record.Name == "Name" then
			local name = PropertyParser.stringValue(record)
			if name ~= nil then
				return name
			end
		end
	end
	return nil
end

local loadNested

-- Creates the instance for one item and assigns its properties (not its children).
local function constructItem(ctx, item)
	local instance, consumed = InstanceFactory.create(ctx, item)
	-- Register before anything else so every created instance is a valid
	-- reference target, whatever class it ended up as.
	ctx.References:register(item.Referent, instance)

	if ctx._onConstruct then
		ctx._onConstruct(instance, item.Class)
	end

	local isPartOp = CsgReconstructor.isPartOperation(item.Class)
	if isPartOp then
		local merged = table.clone(consumed)
		for key in pairs(CsgReconstructor.CONSUMED_PROPERTIES) do
			merged[key] = true
		end
		consumed = merged
	end

	local info = { Class = item.Class, Referent = item.Referent, Instance = nameOf(item) }
	for _, record in ipairs(item.Properties) do
		PropertyAssigner.assign(ctx, instance, record, info, consumed)
	end
	if isPartOp then
		CsgReconstructor.reconstruct(ctx, instance, item, loadNested)
	end
	-- Nothing reads this item's records again; let them go while the rest of the
	-- document is still needed (binary items rebuild them lazily if asked).
	item.Properties = nil
	return instance
end

-- Builds the hierarchy below `rootItem` depth-first with an explicit stack (an
-- untrusted file may nest arbitrarily deep). Order of operations matches a
-- recursive build: a child's whole subtree is finished, counted and yielded
-- for before the child is parented, then the next sibling starts.
local function buildTree(ctx, rootItem)
	local rootInstance = constructItem(ctx, rootItem)
	local stack = { { Item = rootItem, Instance = rootInstance, Next = 1 } }
	while #stack > 0 do
		local frame = stack[#stack]
		local childItem = frame.Item.Children[frame.Next]
		if childItem ~= nil then
			frame.Next += 1
			table.insert(stack, { Item = childItem, Instance = constructItem(ctx, childItem), Next = 1 })
		else
			table.remove(stack)
			ctx.InstanceCount += 1
			maybeYield(ctx)
			local parentFrame = stack[#stack]
			if parentFrame then
				local ok, err = pcall(function()
					frame.Instance.Parent = parentFrame.Instance
				end)
				if not ok then
					ctx.Diagnostics:increment("PropertiesFailed")
					ctx.Diagnostics:fail({ Class = frame.Item.Class, Referent = frame.Item.Referent, Property = "Parent" },
						"ParentAssignment", "could not parent to " .. tostring(parentFrame.Item.Class) .. ": " .. tostring(err))
				end
			end
		end
	end
	return rootInstance
end

local function recordDocumentIssues(ctx, model)
	for _, issue in ipairs(model.Issues) do
		local category = issue.Category or "Document"
		if issue.Severity == "Error" then
			ctx.Diagnostics:fail(nil, category, issue.Message)
		else
			ctx.Diagnostics:warn(nil, category, issue.Message)
		end
	end
	for _, message in ipairs(model.SharedStrings.Errors) do
		ctx.Diagnostics:fail(nil, "SharedStrings", message)
	end
	local loaded = 0
	for _ in pairs(model.SharedStrings.Values) do
		loaded += 1
	end
	ctx.Diagnostics:increment("SharedStringsLoaded", loaded)
	ctx.SharedStrings = model.SharedStrings.Values
end

-- `forParse`: parse() returns the XML tree, which the scanner does not build.
local function readModel(data, ctx, format: string?, forParse: boolean?)
	return Document.read(data, {
		Format = format,
		Limits = ctx.Options.Limits,
		BinaryRegistry = ctx.Options.BinaryRegistry,
		-- custom RBXMX handlers expect XML nodes for every property, so they bypass the scanner
		FastXml = not forParse and ctx.Options.XmlFastPath and ctx.Options.Registry == nil,
	})
end

-- Internal nested-document load for embedded CSG ChildData / ChildData2 /
-- AssetData payloads. Reuses Document.read, SharedStrings, ReferenceResolver
-- and buildTree while keeping the caller's Diagnostics, rollback list and CSG
-- resource limits, and isolating referents/SharedStrings to the inner document.
loadNested = function(parentCtx, data: string, format: string?, onConstruct)
	local nestedOptions = table.clone(parentCtx.Options)
	-- Embedded CSG documents are untrusted: never run serialized scripts.
	nestedOptions.ScriptBuilder = function(spec)
		parentCtx.Diagnostics:warn({ Class = spec.type }, "CsgEmbeddedScript",
			"script inside embedded CSG payload was created inert (Source not assigned)")
		return Instance.new(spec.type)
	end
	local nestedCtx = setmetatable({
		Options = nestedOptions,
		Diagnostics = parentCtx.Diagnostics,
		Registry = rawget(parentCtx, "Registry"),
		References = ReferenceResolver.new(parentCtx.Diagnostics),
		SharedStrings = {},
		Created = parentCtx.Created,
		InstanceCount = 0,
		_services = parentCtx._services,
		_sourceMaker = false,
		_csg = parentCtx._csg,
		_onConstruct = onConstruct,
	}, Context)

	local model, err = readModel(data, nestedCtx, format)
	if not model then
		error(tostring(err), 0)
	end
	recordDocumentIssues(nestedCtx, model)
	local roots = {}
	for _, item in ipairs(model.Items) do
		table.insert(roots, buildTree(nestedCtx, item))
	end
	nestedCtx.References:resolveAll()
	return roots
end

-- Loads RBXMX text or RBXM binary data (detected automatically unless `format`
-- is "xml" or "binary"). Returns root instances, report. Raises a descriptive
-- error for malformed input and (in Strict mode) for the first problem found;
-- instances created so far are destroyed in that case.
function Loader.load(data: string, options, format: string?)
	local ctx = Context.new(options)
	local model, err = readModel(data, ctx, format)
	if not model then
		error("[vLoader] " .. tostring(err), 0)
	end

	local roots = {}
	local ok, failure = pcall(function()
		recordDocumentIssues(ctx, model)
		for _, item in ipairs(model.Items) do
			table.insert(roots, buildTree(ctx, item))
		end
		ctx.References:resolveAll()
	end)
	if not ok then
		for _, created in ipairs(ctx.Created) do
			pcall(function() created:Destroy() end)
		end
		error(failure, 0)
	end

	local report = ctx.Diagnostics:toReport()
	report.Version = model.Version
	report.Format = model.Format
	return roots, report
end

-- Parses without creating Instances. XML results keep their original shape
-- (Version, Document, Root, Items, SharedStrings) and add Format/Issues;
-- binary results describe the same normalized Items plus Header, Metadata and
-- Chunks. Options only matter for RBXM (`Limits`).
function Loader.parse(data: string, options, format: string?)
	local ctx = Context.new(options)
	local model, err = readModel(data, ctx, format, true)
	if not model then
		error("[vLoader] " .. tostring(err), 0)
	end
	local items
	if model.Format == "binary" then
		-- Binary items already are plain data with lazily built properties.
		items = model.Items
	else
		items = {}
		for _, item in ipairs(model.Items) do
			table.insert(items, Document.describe(item))
		end
	end
	return {
		Format = model.Format,
		Version = model.Version,
		Document = model.Document,
		Root = model.Root,
		Items = items,
		SharedStrings = model.SharedStrings.Values,
		Issues = model.Issues,
		Header = model.Header,
		Metadata = model.Metadata,
		Chunks = model.Chunks,
	}
end

-- Checks structure, types, values and references without creating Instances.
-- Returns { Valid, Format, Errors, Warnings, UnsupportedTypes } (lists of
-- entries). Never raises for bad input.
function Loader.validate(data: string, options, format: string?)
	local result = { Valid = true, Errors = {}, Warnings = {}, UnsupportedTypes = {} }
	local function addError(message, info)
		local entry = info and table.clone(info) or {}
		entry.Message = message
		table.insert(result.Errors, entry)
	end

	local okCtx, ctx = pcall(Context.new, options)
	if not okCtx then
		addError(tostring(ctx))
		result.Valid = false
		return result
	end
	local model, err, category = readModel(data, ctx, format)
	if not model then
		addError(tostring(err), { Category = category })
		result.Valid = false
		return result
	end
	result.Format = model.Format
	for _, issue in ipairs(model.Issues) do
		if issue.Severity == "Error" then
			addError(issue.Message, { Category = issue.Category })
		else
			table.insert(result.Warnings, { Message = issue.Message, Category = issue.Category })
		end
	end
	for _, message in ipairs(model.SharedStrings.Errors) do
		addError(message)
	end
	ctx.SharedStrings = model.SharedStrings.Values

	local referents = {}
	local refs = {}
	local info = {} -- one scratch table; entries that keep it take their own copy
	Document.walk(model.Items, function(item)
		local referent = item.Referent
		if referent then
			if referents[referent] then
				table.insert(result.Warnings, { Message = "duplicate referent '" .. referent .. "'", Referent = referent })
			end
			referents[referent] = true
		end
		local class = item.Class
		info.Class, info.Referent, info.Property, info.Type = class, referent, nil, nil
		if class == nil or class == "" then
			addError("item has no class name" .. (item.Line and (" (line " .. tostring(item.Line) .. ")") or ""), info)
			return
		end
		for _, record in ipairs(item.Properties) do
			info.Property, info.Type = record.Name, record.Type
			if not info.Property then
				addError("property has no name" .. (record.Line and (" (line " .. tostring(record.Line) .. ")") or ""), info)
				continue
			end
			if PropertyMap.resolve(info.Property) == "Skip" then
				continue
			end
			local status, value = PropertyParser.decode(ctx.Registry, ctx, record, info)
			if status == PropertyParser.Status.Unsupported then
				local entry = table.clone(info)
				entry.Message = value
				table.insert(result.UnsupportedTypes, entry)
			elseif status == PropertyParser.Status.Invalid then
				addError(value, info)
			elseif status == PropertyParser.Status.Ok and type(value) == "table" and rawget(value, "__vLoaderMarker") == "Reference" then
				table.insert(refs, { Referent = value.Referent, Info = table.clone(info) })
			end
		end
	end)
	for _, ref in ipairs(refs) do
		if ref.Referent ~= "null" and not referents[ref.Referent] then
			addError("reference to unknown referent '" .. ref.Referent .. "'", ref.Info)
		end
	end

	result.Valid = #result.Errors == 0 and not (ctx.Options.Strict and #result.UnsupportedTypes > 0)
	return result
end

return Loader
