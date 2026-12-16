--!nonstrict
-- Test entry point: installs the Roblox mock, loads every spec in Specs/ and
-- runs them. Started by tools/run-tests.py.

local RobloxMock = require(script.Parent.Mock.RobloxMock)
RobloxMock.install()

local T = require(script.Parent.Framework)

local specs = script.Parent.Specs:GetChildren()
table.sort(specs, function(a, b)
	return a.Name < b.Name
end)
for _, spec in ipairs(specs) do
	require(spec)
end

local ok = T.run(__FILTER, {
	before = function()
		RobloxMock.newWorld()
	end,
})
return ok
