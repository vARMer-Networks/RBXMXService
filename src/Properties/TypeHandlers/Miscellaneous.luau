--!nonstrict
-- Font (and future one-off types).

local Node = require(script.Parent.Parent.Parent.XML.Node)
local Fields = require(script.Parent.Parent.Parent.Utilities.Fields)
local EnumParser = require(script.Parent.Parent.Parent.Serialization.EnumParser)
local Values = require(script.Parent.Parent.Parent.Serialization.Values)

local Miscellaneous = {}

local function enumFromText(enumType, text)
	local number = Fields.parseNumber(text)
	if number then
		return EnumParser.fromEnum(enumType, number)
	end
	return EnumParser.fromName(enumType, text)
end

function Miscellaneous.register(registry)
	registry:register("Font", function(node)
		-- <Family><url>...</url></Family> (current) or <Family>text</Family>
		local family = nil
		local familyNode = Node.firstChild(node, "Family")
		if familyNode then
			local url = Node.firstChild(familyNode, "url") or Node.firstChild(familyNode, "uri")
			local text = url and Node.trimmedText(url) or Node.trimmedText(familyNode)
			if text ~= "" then
				family = text
			end
		end
		local weight = nil
		local weightText = Node.childText(node, "Weight")
		if weightText then
			local item, err = enumFromText(Enum.FontWeight, weightText)
			if not item then return nil, "Weight: " .. err end
			weight = item
		end
		local style = nil
		local styleText = Node.childText(node, "Style")
		if styleText then
			local item, err = enumFromText(Enum.FontStyle, styleText)
			if not item then return nil, "Style: " .. err end
			style = item
		end
		return Values.font(family, weight, style)
	end)
end

return Miscellaneous
