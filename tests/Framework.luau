--!nonstrict
-- Minimal test framework: describe / it / expect, run by tests/Main.

local T = {}

local tests = {}
local prefix = {}

function T.describe(name: string, body)
	table.insert(prefix, name)
	body()
	table.remove(prefix)
end

function T.it(name: string, body)
	table.insert(tests, { Name = table.concat(prefix, " > ") .. (#prefix > 0 and " > " or "") .. name, Body = body })
end

function T.skip(name: string, reason: string)
	table.insert(tests, { Name = table.concat(prefix, " > ") .. (#prefix > 0 and " > " or "") .. name, Skip = reason })
end

----------------------------------------------------------------------
-- Assertions
----------------------------------------------------------------------

local function show(value, depth)
	depth = depth or 0
	if type(value) == "string" then
		return string.format("%q", value)
	elseif type(value) ~= "table" then
		return tostring(value)
	end
	local mt = getmetatable(value)
	if mt and mt.__tostring then
		return tostring(value)
	end
	if depth > 2 then
		return "{...}"
	end
	local parts = {}
	local keys = {}
	for key in pairs(value) do
		table.insert(keys, key)
	end
	table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
	for i, key in ipairs(keys) do
		if i > 12 then
			table.insert(parts, "...")
			break
		end
		table.insert(parts, tostring(key) .. " = " .. show(value[key], depth + 1))
	end
	return "{ " .. table.concat(parts, ", ") .. " }"
end
T.show = show

local function deepEqual(a, b, seen)
	if a == b then
		return true
	end
	if a ~= a and b ~= b then
		return true -- NaN equals NaN for comparison purposes
	end
	if type(a) ~= "table" or type(b) ~= "table" then
		return false
	end
	local mt = getmetatable(a)
	if mt and mt.__eq then
		return false -- __eq already said no
	end
	seen = seen or {}
	if seen[a] == b then
		return true
	end
	seen[a] = b
	for key, value in pairs(a) do
		if not deepEqual(value, b[key], seen) then
			return false
		end
	end
	for key in pairs(b) do
		if a[key] == nil then
			return false
		end
	end
	return true
end
T.deepEqual = deepEqual

-- Like deepEqual, but numbers match within a relative tolerance (default
-- 1e-5), for values that went through different decimal/float encodings.
local function approxEqual(a, b, tolerance, seen)
	tolerance = tolerance or 1e-5
	if type(a) == "number" and type(b) == "number" then
		if a == b or (a ~= a and b ~= b) then
			return true
		end
		if a ~= a or b ~= b or a == math.huge or b == math.huge or a == -math.huge or b == -math.huge then
			return false
		end
		return math.abs(a - b) <= tolerance * math.max(1, math.abs(a), math.abs(b))
	end
	if type(a) ~= "table" or type(b) ~= "table" then
		return a == b
	end
	for key, value in pairs(a) do
		if not approxEqual(value, b[key], tolerance) then
			return false
		end
	end
	for key in pairs(b) do
		if a[key] == nil then
			return false
		end
	end
	return true
end
T.approxEqual = approxEqual

local function fail(message: string)
	error({ AssertionFailure = true, Message = message }, 0)
end

local Expectation = {}
Expectation.__index = Expectation

function T.expect(actual)
	return setmetatable({ actual = actual }, Expectation)
end

function Expectation:toBe(expected)
	if self.actual ~= expected then
		fail("expected " .. show(expected) .. " but got " .. show(self.actual))
	end
end

function Expectation:toEqual(expected)
	if not deepEqual(self.actual, expected) then
		fail("expected " .. show(expected) .. " but got " .. show(self.actual))
	end
end

function Expectation:toBeTruthy()
	if not self.actual then
		fail("expected a truthy value but got " .. show(self.actual))
	end
end

function Expectation:toBeFalsy()
	if self.actual then
		fail("expected a falsy value but got " .. show(self.actual))
	end
end

function Expectation:toBeNil()
	if self.actual ~= nil then
		fail("expected nil but got " .. show(self.actual))
	end
end

function Expectation:toBeCloseTo(expected: number, tolerance: number?)
	tolerance = tolerance or 1e-6
	if type(self.actual) ~= "number" or math.abs(self.actual - expected) > tolerance then
		fail("expected " .. tostring(expected) .. " (+/- " .. tostring(tolerance) .. ") but got " .. show(self.actual))
	end
end

-- string contains substring (plain) or list contains element
function Expectation:toContain(needle)
	local actual = self.actual
	if type(actual) == "string" then
		if not string.find(actual, needle, 1, true) then
			fail("expected " .. show(actual) .. " to contain " .. show(needle))
		end
	elseif type(actual) == "table" then
		for _, value in ipairs(actual) do
			if value == needle or deepEqual(value, needle) then
				return
			end
		end
		fail("expected " .. show(actual) .. " to contain " .. show(needle))
	else
		fail("toContain needs a string or a list, got " .. type(actual))
	end
end

function Expectation:toHaveLength(length: number)
	if #self.actual ~= length then
		fail("expected length " .. length .. " but got " .. #self.actual .. ": " .. show(self.actual))
	end
end

-- Calls the function and expects it to raise; optionally checks that the
-- message contains `substring`. Returns the message.
function Expectation:toThrow(substring: string?)
	local ok, err = pcall(self.actual)
	if ok then
		fail("expected the function to raise an error but it returned normally")
	end
	local message = type(err) == "table" and (err.Message or tostring(err)) or tostring(err)
	if substring and not string.find(message, substring, 1, true) then
		fail("expected the error to contain " .. show(substring) .. " but it was " .. show(message))
	end
	return message
end

----------------------------------------------------------------------
-- Runner
----------------------------------------------------------------------

function T.run(filter: string?, hooks)
	local passed, failed, skipped = 0, 0, 0
	local failures = {}
	for _, test in ipairs(tests) do
		if filter and filter ~= "" and not string.find(string.lower(test.Name), string.lower(filter), 1, true) then
			continue
		end
		if test.Skip then
			skipped += 1
			print("SKIP  " .. test.Name .. " (" .. test.Skip .. ")")
			continue
		end
		if hooks and hooks.before then
			hooks.before()
		end
		local ok, err = xpcall(test.Body, function(e)
			return { Error = e, Trace = debug.traceback("", 2) }
		end)
		if ok then
			passed += 1
			print("PASS  " .. test.Name)
		else
			failed += 1
			local e = err.Error
			local message
			if type(e) == "table" and e.AssertionFailure then
				message = e.Message
			else
				message = "error: " .. tostring(e)
			end
			print("FAIL  " .. test.Name)
			print("      " .. string.gsub(message, "\n", "\n      "))
			print("      " .. string.gsub(err.Trace, "\n", "\n      "))
			table.insert(failures, test.Name)
		end
	end
	print(string.format("VLOADER-TEST-SUMMARY passed=%d failed=%d skipped=%d", passed, failed, skipped))
	return failed == 0
end

return T
