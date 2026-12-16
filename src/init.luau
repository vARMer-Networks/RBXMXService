--!nonstrict
--[[
	vLoader - modular deserializer for Roblox model files: RBXMX (XML) and RBXM (binary).

	local vLoader = require(path.to.vLoader)
	local instances, report = vLoader.load(modelData, { Debug = false, Strict = false })

	API (the format is detected automatically; the *XML / *Binary variants force one)
	  vLoader.load(data, options?)        -> { Instance }, report
	  vLoader.parse(data, options?)       -> parsed document description (no Instances)
	  vLoader.validate(data, options?)    -> { Valid, Format, Errors, Warnings, UnsupportedTypes }
	  vLoader.loadXML / loadBinary        -> same as load, for RBXMX / RBXM only
	  vLoader.parseXML / parseBinary      -> same as parse, for RBXMX / RBXM only
	  vLoader.detectFormat(data)          -> "xml" | "binary" | nil
	  vLoader.getVersion()                -> string
	  vLoader.createRegistry()            -> TypeRegistry with all built-in handlers (RBXMX)
	  vLoader.createBinaryRegistry()      -> binary type decoder registry (RBXM)
	  vLoader.TypeRegistry / PropertyMap / Diagnostics  (extension points)

	Options: Debug (bool), Strict (bool), WaitInterval (number, 0 disables),
	Registry, BinaryRegistry, Limits (RBXM safety limits), XmlFastPath, ScriptBuilder,
	SourceMakerId, Services. See README.md.
]]

local Loader = require(script.Core.Loader)
local Document = require(script.Core.Document)
local PropertyParser = require(script.Serialization.PropertyParser)
local TypeDecoder = require(script.Binary.TypeDecoder)

local VERSION = "1.2.0"

local vLoader = {}

-- Format is detected from the data. Wrappers (rather than aliases) keep the
-- public signatures fixed: the optional format override stays internal.
function vLoader.load(data, options)
	return Loader.load(data, options)
end

function vLoader.parse(data, options)
	return Loader.parse(data, options)
end

function vLoader.validate(data, options)
	return Loader.validate(data, options)
end

function vLoader.loadXML(xml, options)
	return Loader.load(xml, options, "xml")
end

function vLoader.loadBinary(binary, options)
	return Loader.load(binary, options, "binary")
end

function vLoader.parseXML(xml, options)
	return Loader.parse(xml, options, "xml")
end

function vLoader.parseBinary(binary, options)
	return Loader.parse(binary, options, "binary")
end

function vLoader.detectFormat(data)
	return Document.detect(data)
end

function vLoader.getVersion(): string
	return VERSION
end

function vLoader.createRegistry()
	return PropertyParser.createRegistry()
end

function vLoader.createBinaryRegistry()
	return TypeDecoder.createRegistry()
end

vLoader.TypeRegistry = require(script.Properties.TypeRegistry)
vLoader.PropertyMap = require(script.Properties.PropertyMap)
vLoader.Diagnostics = require(script.Utilities.Diagnostics)

return vLoader
