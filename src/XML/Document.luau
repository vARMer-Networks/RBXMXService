--!nonstrict
-- XML Document Adapter: reads an RBXMX document and produces the normalized
-- document the shared loader consumes (see Core/Document):
--
--   item   = { Class, Referent, Properties = {record}, Children = {item}, Line, Node }
--   record = { Name, Type, Node, Line }
--
-- `Node` keeps the XML element so XML-specific type handlers (including custom
-- ones registered on a TypeRegistry) still receive the node they were written
-- for. Pure data, no Roblox Instances. The adapter is iterative, so a deeply
-- nested document cannot exhaust the stack.

local Parser = require(script.Parent.Parser)
local Node = require(script.Parent.Node)
local SharedStrings = require(script.Parent.Parent.Serialization.SharedStrings)

local XMLDocument = {}

local function adaptItem(node)
	local properties = {}
	local propertyNode = Node.firstChild(node, "Properties")
	if propertyNode then
		for _, child in ipairs(propertyNode.children) do
			if child.tag then
				table.insert(properties, { Name = child.attrs.name, Type = child.tag, Node = child, Line = child.line })
			end
		end
	end
	return {
		Class = node.attrs.class,
		Referent = node.attrs.referent,
		Properties = properties,
		Children = {},
		Line = node.line,
		Node = node,
	}
end

-- Builds normalized items for `nodes` and, iteratively, for all descendants.
local function adaptItems(nodes)
	local roots = {}
	local pending = {}
	for _, node in ipairs(nodes) do
		local item = adaptItem(node)
		table.insert(roots, item)
		table.insert(pending, item)
	end
	while #pending > 0 do
		local item = table.remove(pending)
		for _, childNode in ipairs(Node.childrenWithTag(item.Node, "Item")) do
			local child = adaptItem(childNode)
			table.insert(item.Children, child)
			table.insert(pending, child)
		end
	end
	return roots
end

-- Returns the normalized document or nil + error message. Structural problems
-- that do not prevent loading are returned as `Issues` on the model.
function XMLDocument.read(xml: string)
	if type(xml) ~= "string" then
		return nil, "input must be a string containing RBXMX XML, got " .. type(xml)
	end
	local document, err = Parser.parse(xml)
	if not document then
		return nil, err
	end
	local root = document.children[1]
	if root.tag ~= "roblox" then
		return nil, string.format("not an RBXMX file: root element is <%s>, expected <roblox>", tostring(root.tag))
	end
	local issues = {}
	local version = root.attrs.version
	if version ~= nil and version ~= "4" then
		table.insert(issues, { Severity = "Warning", Message = "unexpected <roblox> version '" .. version .. "' (expected 4); loading may be incomplete" })
	end
	if version == nil then
		table.insert(issues, { Severity = "Warning", Message = "<roblox> element has no version attribute" })
	end
	return {
		Format = "xml",
		Document = document,
		Root = root,
		Version = version,
		Items = adaptItems(Node.childrenWithTag(root, "Item")),
		SharedStrings = SharedStrings.parse(root),
		Issues = issues,
	}, nil
end

return XMLDocument
