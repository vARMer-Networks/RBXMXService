--!nonstrict
-- CFrame / CoordinateFrame / OptionalCoordinateFrame.

local Node = require(script.Parent.Parent.Parent.XML.Node)
local Fields = require(script.Parent.Parent.Parent.Utilities.Fields)
local TypeRegistry = require(script.Parent.Parent.TypeRegistry)
local Values = require(script.Parent.Parent.Parent.Serialization.Values)

local CFrameHandlers = {}

local function parseCFrame(node)
	local v, err = Fields.numbers(node, Values.CFrameComponents)
	if not v then
		return nil, err
	end
	return Values.cframe(v)
end

function CFrameHandlers.register(registry)
	registry:register("CoordinateFrame", parseCFrame)
	registry:register("CFrame", parseCFrame)

	registry:register("OptionalCoordinateFrame", function(node)
		local inner = Node.firstChild(node, "CFrame") or Node.firstChild(node, "CoordinateFrame")
		if not inner then
			return TypeRegistry.NoValue
		end
		return parseCFrame(inner)
	end)
end

return CFrameHandlers
