--!nonstrict
-- Turns serialized numeric tokens into real EnumItems.
--
-- A token's enum type depends on class + property, so it is never guessed
-- from the number. At assignment time the live instance tells us: the
-- property's current value is an EnumItem whose EnumType we search. For
-- values needed before an instance exists (MeshPart fidelity) callers pass
-- the Enum explicitly via fromEnum.

local EnumParser = {}

-- GetEnumItems() builds a new table on every call and the lookup was a linear
-- scan, executed for every enum value of every instance. An enum type never
-- changes, so index it once: enumType -> { [value] = item }.
local itemsByValue = setmetatable({}, { __mode = "k" })

local function indexOf(enumType)
	local index = itemsByValue[enumType]
	if index == nil then
		index = {}
		for _, item in ipairs(enumType:GetEnumItems()) do
			if index[item.Value] == nil then
				index[item.Value] = item -- first item wins, like the linear scan
			end
		end
		itemsByValue[enumType] = index
	end
	return index
end

function EnumParser.fromEnum(enumType, value: number): (any?, string?)
	local item = indexOf(enumType)[value]
	if item ~= nil then
		return item, nil
	end
	return nil, string.format("%d is not a valid value of Enum.%s", value, tostring(enumType))
end

function EnumParser.fromName(enumType, name: string): (any?, string?)
	for _, item in ipairs(enumType:GetEnumItems()) do
		if item.Name == name then
			return item, nil
		end
	end
	return nil, string.format("'%s' is not a member of Enum.%s", name, tostring(enumType))
end

local function readProperty(instance, propertyName)
	return instance[propertyName]
end

-- The enum type of a property is fixed by class + property. Remember it so the
-- live property is read once per class/property instead of once per value.
local enumTypes = {} -- class name -> property name -> EnumType

-- Resolves `value` against the enum type of instance[propertyName].
function EnumParser.fromInstanceProperty(instance, propertyName: string, value: number): (any?, string?)
	local className = instance.ClassName
	local byProperty = enumTypes[className]
	if byProperty == nil then
		byProperty = {}
		enumTypes[className] = byProperty
	end
	local enumType = byProperty[propertyName]
	if enumType == nil then
		local readOk, current = pcall(readProperty, instance, propertyName)
		if not readOk then
			return nil, "cannot determine enum type: " .. tostring(current)
		end
		if typeof(current) ~= "EnumItem" then
			return nil, string.format("property is %s, not an enum", typeof(current))
		end
		enumType = current.EnumType
		byProperty[propertyName] = enumType
	end
	return EnumParser.fromEnum(enumType, value)
end

return EnumParser
