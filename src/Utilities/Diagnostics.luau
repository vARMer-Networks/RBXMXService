--!nonstrict
-- Collects warnings, errors, skipped properties, unsupported types and
-- statistics for one load operation. One instance per load (see Context), so
-- nothing leaks between loads.
--
-- Every entry is a table with (where known): Category, Message, Class,
-- Instance (name), Referent, Property, Type, Reason.

local Diagnostics = {}
Diagnostics.__index = Diagnostics

local STAT_NAMES = {
	"InstancesCreated",
	"PropertiesAssigned",
	"PropertiesSkipped",
	"PropertiesFailed",
	"ReferencesResolved",
	"ReferencesFailed",
	"SharedStringsLoaded",
	"SharedStringsUnresolved",
	"ClassesSubstituted",
	"CsgReconstructed",
}

function Diagnostics.new(options)
	options = options or {}
	local statistics = {}
	for _, name in ipairs(STAT_NAMES) do
		statistics[name] = 0
	end
	return setmetatable({
		Debug = options.Debug == true,
		Strict = options.Strict == true,
		Statistics = statistics,
		Warnings = {},
		Errors = {},
		UnsupportedTypes = {},
		SkippedProperties = {},
	}, Diagnostics)
end

-- Human-readable one-line form of an entry.
function Diagnostics.format(entry): string
	local where = {}
	if entry.Class then
		table.insert(where, entry.Class)
	end
	if entry.Property then
		table.insert(where, (#where > 0 and "." or "") .. entry.Property)
	end
	local subject = table.concat(where)
	if entry.Type then
		subject ..= " (" .. entry.Type .. ")"
	end
	local owner = entry.Instance or entry.Referent
	if owner then
		subject ..= " on '" .. tostring(owner) .. "'"
	end
	local category = entry.Category and ("[" .. entry.Category .. "] ") or ""
	if subject ~= "" then
		return category .. subject .. ": " .. (entry.Message or "")
	end
	return category .. (entry.Message or "")
end

local function build(info, category: string, message: string)
	local entry = {}
	if info then
		for key, value in pairs(info) do
			entry[key] = value
		end
	end
	entry.Category = category
	entry.Message = message
	entry.Reason = entry.Reason or message
	return entry
end

function Diagnostics:log(...)
	if self.Debug then
		print("[vLoader]", ...)
	end
end

function Diagnostics:increment(statistic: string, amount: number?)
	self.Statistics[statistic] = (self.Statistics[statistic] or 0) + (amount or 1)
end

-- Raises a descriptive error; used by strict mode.
function Diagnostics:abort(entry)
	error("[vLoader] strict mode aborted loading: " .. Diagnostics.format(entry), 0)
end

function Diagnostics:warn(info, category: string, message: string)
	local entry = build(info, category, message)
	table.insert(self.Warnings, entry)
	if self.Debug then
		warn("[vLoader] " .. Diagnostics.format(entry))
	end
	return entry
end

-- Records an error. In strict mode this aborts the load.
function Diagnostics:fail(info, category: string, message: string)
	local entry = build(info, category, message)
	table.insert(self.Errors, entry)
	if self.Debug then
		warn("[vLoader] " .. Diagnostics.format(entry))
	end
	if self.Strict then
		self:abort(entry)
	end
	return entry
end

-- A property that was deliberately or unavoidably not applied.
function Diagnostics:skip(info, category: string, message: string)
	local entry = build(info, category, message)
	table.insert(self.SkippedProperties, entry)
	self:increment("PropertiesSkipped")
	self:log("skipped " .. Diagnostics.format(entry))
	return entry
end

-- A serialized type with no registered handler. Aborts in strict mode.
function Diagnostics:unsupported(info, message: string?)
	local entry = build(info, "UnsupportedType", message or ("no handler registered for type '" .. tostring(info and info.Type) .. "'"))
	table.insert(self.UnsupportedTypes, entry)
	self:increment("PropertiesSkipped")
	if self.Debug then
		warn("[vLoader] " .. Diagnostics.format(entry))
	end
	if self.Strict then
		self:abort(entry)
	end
	return entry
end

function Diagnostics:toReport()
	return {
		Success = #self.Errors == 0 and #self.UnsupportedTypes == 0,
		Statistics = table.clone(self.Statistics),
		Warnings = self.Warnings,
		Errors = self.Errors,
		UnsupportedTypes = self.UnsupportedTypes,
		SkippedProperties = self.SkippedProperties,
	}
end

return Diagnostics
