--!nonstrict
-- Strings, numbers, booleans, enums-as-tokens, BrickColor, references,
-- content and binary payloads.

local Node = require(script.Parent.Parent.Parent.XML.Node)
local Fields = require(script.Parent.Parent.Parent.Utilities.Fields)
local BinaryString = require(script.Parent.Parent.Parent.Serialization.BinaryString)
local ContentParser = require(script.Parent.Parent.Parent.Serialization.ContentParser)
local SharedStrings = require(script.Parent.Parent.Parent.Serialization.SharedStrings)
local Values = require(script.Parent.Parent.Parent.Serialization.Values)

local Primitive = {}

local function integerNode(node)
	local value = Fields.parseNumber(Node.rawText(node))
	if value == nil then
		return nil, "expected a number, got '" .. Node.trimmedText(node) .. "'"
	end
	return value, nil
end

function Primitive.register(registry)
	-- string / ProtectedString: exact text, never trimmed
	local function exactText(node)
		return Node.rawText(node)
	end
	registry:register("string", exactText)
	registry:register("ProtectedString", exactText)

	registry:register("BinaryString", function(node)
		return BinaryString.decode(node)
	end)

	registry:register("SharedString", function(node, ctx)
		local key = Node.trimmedText(node)
		if key == "" then
			return nil, "SharedString has no identifier"
		end
		return SharedStrings.resolve(ctx, key)
	end)

	registry:register("bool", function(node)
		local text = Node.trimmedText(node)
		if text == "true" then
			return true
		elseif text == "false" then
			return false
		end
		return nil, "expected 'true' or 'false', got '" .. text .. "'"
	end)

	for _, name in ipairs({ "float", "double", "int", "int64" }) do
		registry:register(name, integerNode)
	end

	-- token: the enum type depends on class + property, so resolve lazily
	-- against the live instance.
	registry:register("token", function(node)
		local number = Fields.parseNumber(Node.rawText(node))
		if number == nil or number ~= math.floor(number) then
			return nil, "token must be an integer, got '" .. Node.trimmedText(node) .. "'"
		end
		return Values.token(number)
	end)

	-- BrickColor: a plain integer (palette number)
	registry:register("BrickColor", function(node)
		local number = Fields.parseNumber(Node.rawText(node))
		if number == nil or number ~= math.floor(number) then
			return nil, "BrickColor must be an integer palette number, got '" .. Node.trimmedText(node) .. "'"
		end
		return Values.brickColor(number)
	end)

	registry:register("Ref", function(node)
		local text = Node.trimmedText(node)
		if text == "" then
			text = "null"
		end
		return Values.reference(text)
	end)

	local function content(node)
		local descriptor, err = ContentParser.parse(node)
		if not descriptor then
			return nil, err
		end
		return Values.content(descriptor)
	end
	registry:register("Content", content)
	registry:register("ContentId", content)

	registry:register("SecurityCapabilities", function(node)
		return Fields.packedInteger(node)
	end)
end

return Primitive
