--!nonstrict
-- Vector and UDim style types.

local Node = require(script.Parent.Parent.Parent.XML.Node)
local Fields = require(script.Parent.Parent.Parent.Utilities.Fields)
local Values = require(script.Parent.Parent.Parent.Serialization.Values)

local Vector = {}

function Vector.register(registry)
	registry:register("Vector3", function(node)
		local v, err = Fields.numbers(node, { "X", "Y", "Z" })
		if not v then return nil, err end
		return Vector3.new(v[1], v[2], v[3])
	end)

	registry:register("Vector2", function(node)
		local v, err = Fields.numbers(node, { "X", "Y" })
		if not v then return nil, err end
		return Vector2.new(v[1], v[2])
	end)

	registry:register("Vector3int16", function(node)
		local v, err = Fields.numbers(node, { "X", "Y", "Z" })
		if not v then return nil, err end
		return Values.vector3int16(v[1], v[2], v[3])
	end)

	registry:register("Vector2int16", function(node)
		local v, err = Fields.numbers(node, { "X", "Y" })
		if not v then return nil, err end
		return Values.vector2int16(v[1], v[2])
	end)

	registry:register("UDim", function(node)
		local v, err = Fields.numbers(node, { "S", "O" })
		if not v then return nil, err end
		return UDim.new(v[1], v[2])
	end)

	registry:register("UDim2", function(node)
		local v, err = Fields.numbers(node, { "XS", "XO", "YS", "YO" })
		if not v then return nil, err end
		return UDim2.new(v[1], v[2], v[3], v[4])
	end)

	local function corner(parent, tag)
		local child = Node.firstChild(parent, tag)
		if not child then
			return nil, "missing <" .. tag .. "> element"
		end
		return Fields.numbers(child, { "X", "Y" })
	end

	local function rect(node)
		local min, err = corner(node, "min")
		if not min then return nil, err end
		local max, err2 = corner(node, "max")
		if not max then return nil, err2 end
		return Rect.new(min[1], min[2], max[1], max[2])
	end
	registry:register("Rect2D", rect)
	registry:register("Rect", rect)

	registry:register("Ray", function(node)
		local function vec(tag)
			local child = Node.firstChild(node, tag)
			if not child then
				return nil, "missing <" .. tag .. "> element"
			end
			local v, err = Fields.numbers(child, { "X", "Y", "Z" })
			if not v then
				return nil, "<" .. tag .. ">: " .. err
			end
			return Vector3.new(v[1], v[2], v[3])
		end
		local origin, err = vec("origin")
		if not origin then return nil, err end
		local direction, err2 = vec("direction")
		if not direction then return nil, err2 end
		return Ray.new(origin, direction)
	end)

	local function mask(node, tag, bits)
		local child = Node.firstChild(node, tag)
		if not child then
			return nil, "missing <" .. tag .. "> element"
		end
		local value = Fields.parseNumber(Node.rawText(child))
		if value == nil or value ~= math.floor(value) or value < 0 or value >= 2 ^ bits then
			return nil, "<" .. tag .. "> must be an integer between 0 and " .. (2 ^ bits - 1)
		end
		return value
	end

	registry:register("Faces", function(node)
		local m, err = mask(node, "faces", 6)
		if not m then return nil, err end
		return Values.faces(m)
	end)

	registry:register("Axes", function(node)
		local m, err = mask(node, "axes", 3)
		if not m then return nil, err end
		return Values.axes(m)
	end)
end

return Vector
