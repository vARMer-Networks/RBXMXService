--!nonstrict
-- Color3 and Color3uint8.
--
-- Color3 forms: <R>/<G>/<B> floats (0-1); <uint> child or direct text holding
-- a packed 32-bit value. Color3uint8: packed integer in the text, or
-- <R>/<G>/<B> bytes (0-255). Packed values are 0xAARRGGBB; alpha is ignored.

local Node = require(script.Parent.Parent.Parent.XML.Node)
local Fields = require(script.Parent.Parent.Parent.Utilities.Fields)
local Values = require(script.Parent.Parent.Parent.Serialization.Values)

local Color = {}

local function hasElementChildren(node)
	for _, child in ipairs(node.children) do
		if child.tag ~= nil then
			return true
		end
	end
	return false
end

function Color.register(registry)
	registry:register("Color3", function(node)
		if Node.firstChild(node, "R") then
			local v, err = Fields.numbers(node, { "R", "G", "B" })
			if not v then return nil, err end
			return Color3.new(v[1], v[2], v[3])
		end
		local uintNode = Node.firstChild(node, "uint")
		if uintNode then
			local packed, err = Fields.packedInteger(uintNode)
			if not packed then return nil, err end
			return Values.color3Packed(packed)
		end
		if not hasElementChildren(node) then
			local packed, err = Fields.packedInteger(node)
			if not packed then return nil, err end
			return Values.color3Packed(packed)
		end
		return nil, "expected <R>/<G>/<B>, <uint> or a packed integer"
	end)

	registry:register("Color3uint8", function(node)
		if Node.firstChild(node, "R") then
			local v, err = Fields.numbers(node, { "R", "G", "B" })
			if not v then return nil, err end
			for i, n in ipairs(v) do
				if n ~= math.floor(n) or n < 0 or n > 255 then
					return nil, "color byte out of range 0-255: " .. tostring(n)
				end
			end
			return Values.color3Bytes(v[1], v[2], v[3])
		end
		local packed, err = Fields.packedInteger(node)
		if not packed then return nil, err end
		return Values.color3Packed(packed)
	end)
end

return Color
