--!nonstrict
-- Binary Document Adapter: turns the raw record produced by Binary/Parser into
-- the normalized document the shared loader consumes (see Core/Document).
--
-- Items and properties use the same shape as the XML adapter:
--   item     = { Class, Referent, Properties = {record}, Children = {item}, IsService }
--   record   = { Name, Type, TypeId, Value | Error | Unsupported, Category? }
--
-- Decoded values stay in the PROP columns. An item's `Properties` list is built
-- on first access (records share their column's constant fields through a
-- metatable), so a file with millions of property values does not keep millions
-- of record tables alive; the loader releases an item's list once it is built.
-- Referents are converted to the string identifiers the ReferenceResolver
-- works with ("RBX<n>"); the hierarchy is rebuilt from PRNT without touching
-- Roblox Instances.

local Reader = require(script.Parent.Reader)
local Parser = require(script.Parent.Parser)
local TypeDecoder = require(script.Parent.TypeDecoder)

local BinaryDocument = {}

local function issue(issues, severity: string, category: string, message: string)
	table.insert(issues, { Severity = severity, Category = category, Message = message })
end

-- Builds the property records of one item from its class's columns.
local function materialize(item)
	local columns = item._columns
	if columns == nil then
		return {}
	end
	local index = item._index
	local columnList = columns.Columns
	local count = #columnList
	local list = table.create(count)
	for i = 1, count do
		local column = columnList[i]
		local record
		if column.Broken then
			record = setmetatable({}, column.Meta) -- Error / Unsupported come from the column
		else
			local value = column.Values[index]
			local failure = column.Errors and column.Errors[index]
			if failure then
				record = setmetatable({ Error = failure, Category = "InvalidValue" }, column.Meta)
			elseif value == nil then
				record = setmetatable({ Error = "the decoder produced no value" }, column.Meta)
			else
				record = setmetatable({ Value = value }, column.Meta)
				if value == "" and column.IsString then
					record.Empty = true
				end
			end
		end
		list[i] = record
	end
	return list
end

-- Fields that are built on first access: parsing a file never needs the referent
-- strings, and properties are only materialized for items that are read.
local ItemMT = {
	__index = function(item, key)
		if key == "Properties" then
			local list = materialize(item)
			rawset(item, "Properties", list)
			return list
		elseif key == "Referent" then
			local name = TypeDecoder.referentName(rawget(item, "_id"))
			rawset(item, "Referent", name)
			return name
		end
		return nil
	end,
}

-- Leaf instances share one frozen empty child list; a parent gets its own on its first child.
local NO_CHILDREN = table.freeze({})

local function build(raw, limits)
	local issues = raw.Issues

	-- Per-class column lists (chunk order == property order of every instance).
	local classes = {}
	for _, column in ipairs(raw.Columns) do
		local class = classes[column.ClassId]
		if class == nil then
			class = { Columns = {} }
			classes[column.ClassId] = class
		end
		local fields = {
			Name = column.Name,
			Type = column.TypeName or TypeDecoder.hex(column.TypeId),
			TypeId = column.TypeId,
			Category = column.Category,
			Unsupported = column.Unsupported,
			Error = column.Error,
		}
		table.insert(class.Columns, {
			Values = column.Values,
			Errors = column.Errors,
			IsString = column.TypeId == 0x01,
			Meta = { __index = fields },
			Broken = column.Unsupported ~= nil or column.Error ~= nil,
		})
	end

	-- 1. Instances, in INST order.
	local byReferent = {}
	local idOf = {} -- item -> numeric referent
	local all = table.create(raw.TotalInstances)
	for _, classId in ipairs(raw.ClassOrder) do
		local class = raw.Classes[classId]
		local columns = classes[classId]
		for index, referent in ipairs(class.Referents) do
			local item = setmetatable({
				Class = class.Name,
				Children = NO_CHILDREN,
				IsService = class.IsService,
				_id = referent,
				_columns = columns,
				_index = index,
			}, ItemMT)
			byReferent[referent] = item
			idOf[item] = referent
			table.insert(all, item)
		end
	end

	-- 3. Hierarchy from PRNT, in file order (which is sibling order).
	local roots = {}
	local hasParent = {}
	local parents = raw.Parents
	if parents then
		for entry = 1, #parents.Children do
			local childReferent, parentReferent = parents.Children[entry], parents.Parents[entry]
			local child = byReferent[childReferent]
			if child == nil then
				issue(issues, "Error", "InvalidReferent", string.format("PRNT entry %d refers to unknown child referent %d (entry ignored)", entry, childReferent))
			else
				if hasParent[childReferent] then
					issue(issues, "Error", "DuplicateParent", string.format("%s has more than one parent entry; the earlier one was overridden", child.Referent))
					-- (last wins) unlink from the previous parent / root list
					local previous = hasParent[childReferent]
					local list = previous == true and roots or previous.Children
					for i = #list, 1, -1 do
						if list[i] == child then
							table.remove(list, i)
							break
						end
					end
				end
				if parentReferent == -1 then
					table.insert(roots, child)
					hasParent[childReferent] = true
				else
					local parent = byReferent[parentReferent]
					if parent == nil then
						issue(issues, "Error", "MissingParent", string.format("%s refers to unknown parent referent %d; it is treated as a root", child.Referent, parentReferent))
						table.insert(roots, child)
						hasParent[childReferent] = true
					else
						local siblings = parent.Children
						if siblings == NO_CHILDREN then
							siblings = {}
							parent.Children = siblings
						end
						siblings[#siblings + 1] = child
						hasParent[childReferent] = parent
					end
				end
			end
		end
	end
	-- Instances without a PRNT entry are roots (in INST order). Without a PRNT
	-- chunk at all that was already reported once by the parser.
	for _, item in ipairs(all) do
		if not hasParent[idOf[item]] then
			table.insert(roots, item)
			if parents then
				issue(issues, "Error", "MissingParent", string.format("%s has no PRNT entry; it is treated as a root", item.Referent))
			end
		end
	end

	-- 4. Depth limit and cycle detection (iterative: untrusted depth).
	local visited = 0
	local reachable = {}
	local stackItems, stackDepths = {}, {}
	local top = 0
	for i = #roots, 1, -1 do
		top += 1
		stackItems[top], stackDepths[top] = roots[i], 1
	end
	while top > 0 do
		local item, depth = stackItems[top], stackDepths[top]
		stackItems[top], stackDepths[top] = nil, nil
		top -= 1
		visited += 1
		reachable[item] = true
		if depth > limits.MaxDepth then
			Reader.raise("LimitExceeded", string.format("instance hierarchy is deeper than %d levels", limits.MaxDepth))
		end
		local children = item.Children
		for i = #children, 1, -1 do
			top += 1
			stackItems[top], stackDepths[top] = children[i], depth + 1
		end
	end
	if visited < #all then
		local firstLost
		for _, item in ipairs(all) do
			if not reachable[item] then
				firstLost = item
				break
			end
		end
		issue(issues, "Error", "HierarchyCycle", string.format(
			"%d instance(s) form a parent cycle and cannot be reached from any root; they were not loaded (first: %s)",
			#all - visited, firstLost and firstLost.Referent or "?"))
	end

	-- 5. SharedStrings, keyed by their decimal index (what SharedString values carry).
	local sharedValues = {}
	if raw.SharedStrings then
		for index, value in ipairs(raw.SharedStrings) do
			sharedValues[tostring(index - 1)] = value
		end
	end

	return {
		Format = "binary",
		Version = tostring(raw.Header.Version),
		Items = roots,
		ItemCount = #all,
		SharedStrings = { Values = sharedValues, Errors = {} },
		Issues = issues,
		Header = raw.Header,
		Metadata = raw.Metadata and raw.Metadata.Entries or {},
		Chunks = raw.Chunks,
		UnknownChunks = raw.UnknownChunks,
	}
end

-- Returns the normalized document, or nil + message + category.
function BinaryDocument.read(data, limits, registry)
	local raw, err, category = Parser.read(data, limits, registry)
	if not raw then
		return nil, err, category
	end
	local ok, result = pcall(build, raw, limits)
	if ok then
		return result, nil, nil
	end
	if Reader.isError(result) then
		return nil, result.Message, result.Category
	end
	error(result, 0)
end

return BinaryDocument
