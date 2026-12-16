--!nonstrict
-- Creates Roblox Instances for normalized items (see Core/Document), including
-- the specialised paths (scripts, Terrain, MeshPart) and the unknown-class
-- fallback. Returns the instance plus the set of serialized property names it
-- already applied, so PropertyAssigner does not apply them again. It reads the
-- properties it needs up front through PropertyParser.decode, so the same code
-- serves items that came from RBXMX and from RBXM.

local PropertyParser = require(script.Parent.Parent.Serialization.PropertyParser)
local EnumParser = require(script.Parent.Parent.Serialization.EnumParser)
local ContentParser = require(script.Parent.Parent.Serialization.ContentParser)
local TypeRegistry = require(script.Parent.Parent.Properties.TypeRegistry)

local InstanceFactory = {}

local SCRIPT_CLASSES = { Script = true, LocalScript = true, ModuleScript = true }

local function findProperty(item, name: string)
	for _, record in ipairs(item.Properties) do
		if record.Name == name then
			return record
		end
	end
	return nil
end

-- Decodes a named property of `item` with the normal handlers/decoders.
-- Returns status, value-or-message (nil status when the property is absent).
local function readProperty(ctx, item, name: string, info)
	local record = findProperty(item, name)
	if not record then
		return nil
	end
	local scoped = table.clone(info)
	scoped.Property = name
	scoped.Type = record.Type
	return PropertyParser.decode(ctx.Registry, ctx, record, scoped)
end

local function createPlain(ctx, className: string, info)
	local ok, result = pcall(Instance.new, className)
	if ok then
		return result
	end
	ctx.Diagnostics:increment("ClassesSubstituted")
	ctx.Diagnostics:warn(info, "ClassSubstituted",
		("cannot create class '%s' (unsupported, deprecated or removed): %s. Substituting a Folder so children and references still resolve")
			:format(className, tostring(result)))
	local folder = Instance.new("Folder")
	folder.Name = className
	return folder
end

local function createScript(ctx, item, className: string, info)
	local diagnostics = ctx.Diagnostics
	local consumed = {}
	local source: string? = nil

	local status, value = readProperty(ctx, item, "Source", info)
	if status == PropertyParser.Status.Ok and type(value) == "string" then
		source = value
		consumed.Source = true
	elseif status == nil then
		diagnostics:warn(info, "MissingSource", "script has no Source property; creating it empty")
	elseif status == PropertyParser.Status.Unsupported then
		diagnostics:unsupported(table.clone(info), value)
	else
		diagnostics:increment("PropertiesFailed")
		diagnostics:fail(table.clone(info), "InvalidValue", "Source is malformed: " .. tostring(value))
		consumed.Source = true
	end

	-- RunContext (Script only)
	local runContext = nil
	if className == "Script" then
		local rcStatus, rcValue = readProperty(ctx, item, "RunContext", info)
		if rcStatus == PropertyParser.Status.Ok and TypeRegistry.markerOf(rcValue) == "Deferred" then
			local itemValue, err = EnumParser.fromEnum(Enum.RunContext, rcValue.Number)
			if itemValue then
				if itemValue ~= Enum.RunContext.Legacy then
					runContext = itemValue
				end
				consumed.RunContext = true
			else
				diagnostics:increment("PropertiesFailed")
				diagnostics:fail(table.clone(info), "InvalidValue", "RunContext: " .. tostring(err))
				consumed.RunContext = true
			end
		end
	end

	if source == nil then
		local bare = createPlain(ctx, className, info)
		if runContext then
			local ok, err = pcall(function()
				bare.RunContext = runContext
			end)
			if ok then
				diagnostics:increment("PropertiesAssigned")
			else
				diagnostics:increment("PropertiesFailed")
				diagnostics:fail(table.clone(info), "AssignmentFailed", "could not set RunContext: " .. tostring(err))
			end
		end
		return bare, consumed
	end

	local instance = nil
	local builder = ctx.Options.ScriptBuilder
	local spec = { source = source, type = className, runcontext = runContext }
	if builder then
		local ok, result = pcall(builder, spec)
		if ok and typeof(result) == "Instance" then
			instance = result
		else
			diagnostics:fail(table.clone(info), "ScriptBuilder", "custom ScriptBuilder failed: " .. tostring(result))
		end
	else
		local maker = ctx:getSourceMaker()
		if maker then
			local ok, result = pcall(maker, spec)
			if ok and typeof(result) == "Instance" then
				instance = result
			else
				diagnostics:warn(info, "SourceMaker", "SourceMaker failed, trying direct Source assignment: " .. tostring(result))
			end
		end
	end

	if instance == nil then
		-- Direct assignment only works with plugin-level permissions.
		instance = createPlain(ctx, className, info)
		local ok, err = pcall(function()
			instance.Source = source
			if runContext then
				instance.RunContext = runContext
			end
		end)
		if not ok then
			diagnostics:increment("PropertiesFailed")
			diagnostics:fail(table.clone(info), "ScriptSource",
				"could not set script Source (no SourceMaker available and direct assignment failed): " .. tostring(err))
		end
	end
	diagnostics:increment("PropertiesAssigned")
	return instance, consumed
end

-- Reads CollisionFidelity / RenderFidelity before the MeshPart exists.
local function readFidelity(ctx, item, name: string, enumType, info)
	local status, value = readProperty(ctx, item, name, info)
	if status == PropertyParser.Status.Ok and TypeRegistry.markerOf(value) == "Deferred" then
		-- token handlers defer; the enum type is known here, so resolve directly
		local enumItem, err = EnumParser.fromEnum(enumType, value.Number)
		if enumItem then
			return enumItem
		end
		ctx.Diagnostics:fail(table.clone(info), "InvalidValue", name .. ": " .. tostring(err))
	end
	return nil
end

local function meshUri(ctx, item, info)
	-- modern MeshContent wins over legacy MeshId
	for _, name in ipairs({ "MeshContent", "MeshId" }) do
		local status, value = readProperty(ctx, item, name, info)
		if status == PropertyParser.Status.Ok then
			-- RBXMX stores Content; the binary format stores legacy MeshId as a plain string
			local descriptor = nil
			if TypeRegistry.markerOf(value) == "Content" then
				descriptor = value.Descriptor
			elseif type(value) == "string" then
				descriptor = { Kind = "Uri", Uri = value }
			end
			if descriptor and descriptor.Kind == "Uri" and descriptor.Uri ~= "" and descriptor.Uri ~= "null" then
				return descriptor
			end
		end
	end
	return nil
end

local function createMeshPart(ctx, item, info)
	local diagnostics = ctx.Diagnostics
	local descriptor = meshUri(ctx, item, info)
	if not descriptor then
		diagnostics:warn(info, "MissingMesh", "MeshPart has no valid MeshId/MeshContent; creating an empty MeshPart")
		return Instance.new("MeshPart"), {}
	end

	local collision = readFidelity(ctx, item, "CollisionFidelity", Enum.CollisionFidelity, info) or Enum.CollisionFidelity.Default
	local render = readFidelity(ctx, item, "RenderFidelity", Enum.RenderFidelity, info) or Enum.RenderFidelity.Automatic
	local insertService = ctx:getService("InsertService")

	local lastError = "InsertService is unavailable"
	if insertService then
		local attempts = {}
		local content = ContentParser.toContent(descriptor)
		if content ~= nil then
			table.insert(attempts, content)
		end
		table.insert(attempts, descriptor.Uri)
		for _, meshId in ipairs(attempts) do
			local ok, result = pcall(function()
				return insertService:CreateMeshPartAsync(meshId, collision, render)
			end)
			if ok and result then
				-- Textures are NOT applied here: PropertyAssigner handles
				-- TextureID/TextureContent separately, so a texture failure can
				-- never discard a successfully created MeshPart.
				return result, { MeshId = true, MeshContent = true, CollisionFidelity = true, RenderFidelity = true }
			end
			lastError = tostring(result)
		end
	end
	diagnostics:fail(table.clone(info), "MeshCreation",
		("CreateMeshPartAsync failed for '%s': %s. Created an empty MeshPart instead"):format(descriptor.Uri, lastError))
	return Instance.new("MeshPart"), {}
end

-- Creates the instance for `item`. Returns instance (never nil for an Item),
-- consumed-property set, and whether the instance is newly created (false for
-- Terrain, which reuses the workspace's).
function InstanceFactory.create(ctx, item)
	local className = item.Class
	local referent = item.Referent
	local info = { Class = className, Referent = referent }
	local instance, consumed
	local created = true

	if className == nil or className == "" then
		ctx.Diagnostics:fail(info, "MalformedItem", "item has no class name; substituting a Folder")
		instance, consumed = Instance.new("Folder"), {}
	elseif SCRIPT_CLASSES[className] then
		instance, consumed = createScript(ctx, item, className, info)
	elseif className == "Terrain" then
		local workspaceService = ctx:getService("Workspace")
		local terrain = workspaceService and workspaceService:FindFirstChildOfClass("Terrain")
		if terrain then
			instance, consumed, created = terrain, {}, false
		else
			ctx.Diagnostics:warn(info, "MissingTerrain", "no Terrain instance available in Workspace; substituting a Folder")
			instance, consumed = Instance.new("Folder"), {}
			instance.Name = "Terrain"
		end
	elseif className == "MeshPart" then
		instance, consumed = createMeshPart(ctx, item, info)
	else
		instance, consumed = createPlain(ctx, className, info), {}
	end

	if created then
		ctx:track(instance)
		ctx.Diagnostics:increment("InstancesCreated")
	end
	ctx.Diagnostics:log("created " .. tostring(className) .. " (referent " .. tostring(referent) .. ")")
	return instance, consumed
end

return InstanceFactory
