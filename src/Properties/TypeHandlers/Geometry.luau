--!nonstrict
-- Physical/geometric property types.

local Node = require(script.Parent.Parent.Parent.XML.Node)
local Fields = require(script.Parent.Parent.Parent.Utilities.Fields)
local TypeRegistry = require(script.Parent.Parent.TypeRegistry)
local Values = require(script.Parent.Parent.Parent.Serialization.Values)

local Geometry = {}

function Geometry.register(registry)
	registry:register("PhysicalProperties", function(node)
		local custom = Node.childText(node, "CustomPhysics")
		if custom == "false" then
			return TypeRegistry.NoValue -- default physics: leave property untouched
		elseif custom ~= nil and custom ~= "true" then
			return nil, "<CustomPhysics> must be 'true' or 'false', got '" .. custom .. "'"
		end
		local v, err = Fields.numbers(node, { "Density", "Friction", "Elasticity", "FrictionWeight", "ElasticityWeight" })
		if not v then return nil, err end
		-- AcousticAbsorption is only written by newer Studio versions
		local acoustic = nil
		if Node.firstChild(node, "AcousticAbsorption") then
			local a, aerr = Fields.number(node, "AcousticAbsorption")
			if not a then return nil, aerr end
			acoustic = a
		end
		return Values.physicalProperties(v[1], v[2], v[3], v[4], v[5], acoustic)
	end)
end

return Geometry
