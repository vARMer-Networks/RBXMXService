--!nonstrict
-- Shared access to the library under test, the builders and the fixtures.

local Game = script.Parent.Parent.Parent

local Lib = {
	Root = Game.vLoader,
	vLoader = require(Game.vLoader),
	Reader = require(Game.vLoader.Binary.Reader),
	Compression = require(Game.vLoader.Binary.Compression),
	ChunkReader = require(Game.vLoader.Binary.ChunkReader),
	Parser = require(Game.vLoader.Binary.Parser),
	TypeDecoder = require(Game.vLoader.Binary.TypeDecoder),
	BinaryDocument = require(Game.vLoader.Binary.Document),
	Document = require(Game.vLoader.Core.Document),
	Limits = require(Game.vLoader.Utilities.Limits),
	PropertyParser = require(Game.vLoader.Serialization.PropertyParser),
	Context = require(Game.vLoader.Core.Context),
	B = require(script.Parent.BinaryBuilder),
	Mock = require(script.Parent.Parent.Mock.RobloxMock),
	Fixtures = require(script.Parent.Parent.FixtureData),
}

-- Fixture model names that have both formats.
function Lib.fixtureNames()
	local names, seen = {}, {}
	for path in pairs(Lib.Fixtures) do
		local name = string.match(path, "^models/([^/]+)/binary%.rbxm$")
		if name and not seen[name] then
			seen[name] = true
			table.insert(names, name)
		end
	end
	table.sort(names)
	return names
end

function Lib.binaryFixture(name: string): string
	return Lib.Fixtures["models/" .. name .. "/binary.rbxm"]
end

function Lib.xmlFixture(name: string): string
	return Lib.Fixtures["models/" .. name .. "/xml.rbxmx"]
end

-- Resolves limits the way Context does.
function Lib.limits(overrides)
	return Lib.Limits.resolve(overrides)
end

return Lib
