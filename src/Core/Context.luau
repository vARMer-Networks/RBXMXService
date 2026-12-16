--!nonstrict
-- Per-load state: configuration, diagnostics, references, SharedStrings,
-- the type registry and service access. A new Context is created for every
-- load/validate call, so no state can leak between operations.

local Diagnostics = require(script.Parent.Parent.Utilities.Diagnostics)
local ReferenceResolver = require(script.Parent.ReferenceResolver)
local PropertyParser = require(script.Parent.Parent.Serialization.PropertyParser)
local Limits = require(script.Parent.Parent.Utilities.Limits)

local Context = {}
-- The RBXMX handler registry is only needed to decode XML properties, and building it
-- costs several microseconds, so a Context for binary input never creates one.
Context.__index = function(self, key)
	local member = Context[key]
	if member ~= nil then
		return member
	end
	if key == "Registry" then
		local registry = PropertyParser.createRegistry()
		rawset(self, "Registry", registry)
		return registry
	end
	return nil
end

local DEFAULT_WAIT_INTERVAL = 10000

local function normalise(options)
	options = options or {}
	if type(options) ~= "table" then
		error("[vLoader] options must be a table or nil", 3)
	end
	local function check(key: string, expected: string)
		local value = options[key]
		if value ~= nil and type(value) ~= expected then
			error(("[vLoader] option '%s' must be a %s, got %s"):format(key, expected, type(value)), 3)
		end
	end
	check("Debug", "boolean")
	check("Strict", "boolean")
	check("WaitInterval", "number")
	check("ScriptBuilder", "function")
	check("Services", "table")
	check("Registry", "table")
	check("BinaryRegistry", "table")
	check("XmlFastPath", "boolean")
	return {
		Debug = options.Debug == true,
		Strict = options.Strict == true,
		-- number of instances between task.wait() calls; 0 disables yielding
		WaitInterval = options.WaitInterval == nil and DEFAULT_WAIT_INTERVAL or options.WaitInterval,
		ScriptBuilder = options.ScriptBuilder,
		SourceMakerId = options.SourceMakerId or 123068958552495,
		Services = options.Services or {},
		Registry = options.Registry,
		-- RBXM only: decoder registry (Binary/TypeDecoder) and defensive limits
		BinaryRegistry = options.BinaryRegistry,
		-- RBXMX only: use the direct scanner for canonical files (default true)
		XmlFastPath = options.XmlFastPath ~= false,
		Limits = Limits.resolve(options.Limits),
	}
end

function Context.new(options)
	local normalised = normalise(options)
	local diagnostics = Diagnostics.new(normalised)
	return setmetatable({
		Options = normalised,
		Diagnostics = diagnostics,
		Registry = normalised.Registry, -- nil: created on first use (see Context.__index)
		References = ReferenceResolver.new(diagnostics),
		SharedStrings = {},
		Created = {},        -- instances created by this load (for rollback)
		InstanceCount = 0,
		_services = {},
		_sourceMaker = nil,
	}, Context)
end

-- Service lookup; options.Services lets tests/users inject replacements.
function Context:getService(name: string)
	local injected = self.Options.Services[name]
	if injected ~= nil then
		return injected
	end
	if self._services[name] == nil then
		local ok, service = pcall(function()
			return game:GetService(name)
		end)
		self._services[name] = ok and service or false
	end
	return self._services[name] or nil
end

-- Lazily requires the SourceMaker module used to create scripts with Source.
function Context:getSourceMaker()
	if self._sourceMaker == nil then
		local ok, maker = pcall(require, self.Options.SourceMakerId)
		self._sourceMaker = (ok and type(maker) == "function") and maker or false
		if not self._sourceMaker then
			self.Diagnostics:log("SourceMaker unavailable: " .. tostring(maker))
		end
	end
	return self._sourceMaker or nil
end

function Context:track(instance)
	table.insert(self.Created, instance)
end

return Context
