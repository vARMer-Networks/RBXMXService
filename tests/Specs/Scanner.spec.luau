--!nonstrict
-- The RBXMX scanner (src/XML/Scanner) is an optimisation of the generic parser. Its contract:
-- it may only accept a document the generic parser accepts with the same result, and must
-- return nil (so the generic parser runs) for everything else.
local T = require(script.Parent.Parent.Framework)
local Lib = require(script.Parent.Parent.Helpers.Lib)
local Canonical = require(script.Parent.Parent.Helpers.Canonical)
local Scanner = require(Lib.Root.XML.Scanner)
local XMLDocument = require(Lib.Root.XML.Document)
local describe, it, expect = T.describe, T.it, T.expect

local function wrap(items: string): string
	return '<roblox version="4">' .. items .. "</roblox>"
end

local function item(class: string, properties: string, children: string?): string
	return string.format('<Item class="%s" referent="R%d"><Properties>%s</Properties>%s</Item>', class, math.random(1, 1000000), properties, children or "")
end

-- Differences between what the scanner and the generic parser produce (empty = identical).
local function differences(xml: string)
	local fast = Scanner.read(xml)
	local dom = XMLDocument.read(xml)
	if fast == nil then
		return nil, dom ~= nil
	end
	if dom == nil then
		return { "scanner accepted a document the generic parser rejects" }, false
	end
	return Canonical.diff(Canonical.of(dom), Canonical.of(fast)), true
end

describe("RBXMX scanner", function()
	describe("on real Studio files", function()
		for _, name in ipairs(Lib.fixtureNames()) do
			it(name .. " is accepted and decodes like the generic parser", function()
				local xml = Lib.xmlFixture(name)
				local diff, accepted = differences(xml)
				expect(accepted):toBe(true)
				expect(diff ~= nil):toBe(true) -- nil would mean the scanner declined a canonical file
				expect(diff):toEqual({})
			end)
		end
	end)

	describe("direct decoders", function()
		local function decoded(properties: string)
			local model = Scanner.read(wrap(item("Folder", properties)))
			expect(model ~= nil):toBe(true)
			return model.Items[1].Properties
		end

		it("reads the common types without building nodes", function()
			local p = decoded([[
				<string name="Name">Hello &amp; goodbye</string>
				<bool name="Anchored">true</bool>
				<int name="Count">-5</int>
				<float name="Alpha">0.25</float>
				<double name="Big">1e3</double>
				<int64 name="Id">9007199254740991</int64>
				<token name="Material">272</token>
				<Ref name="PrimaryPart">null</Ref>
				<Color3uint8 name="Color3uint8">4288256409</Color3uint8>
				<Vector3 name="size"><X>1</X><Y>2.5</Y><Z>-3</Z></Vector3>
				<Vector2 name="point">
					<X>4</X>
					<Y>5</Y>
				</Vector2>
				<BinaryString name="Tags">b25lAHR3bwA=</BinaryString>
			]])
			local byName = {}
			for _, record in ipairs(p) do
				byName[record.Name] = record
				expect(record.Node):toBeNil()
				expect(record.Value ~= nil):toBe(true)
			end
			expect(byName.Name.Value):toBe("Hello & goodbye")
			expect(byName.Anchored.Value):toBe(true)
			expect(byName.Count.Value):toBe(-5)
			expect(byName.Alpha.Value):toBe(0.25)
			expect(byName.Big.Value):toBe(1000)
			expect(byName.Id.Value):toBe(9007199254740991)
			expect(byName.Material.Value.Number):toBe(272)
			expect(byName.PrimaryPart.Value.Referent):toBe("null")
			expect(byName.Color3uint8.Value):toBe(Color3.new(1, 0.5, 0.25).R == 1 and byName.Color3uint8.Value or nil)
			expect(byName.size.Value):toBe(Vector3.new(1, 2.5, -3))
			expect(byName.point.Value):toBe(Vector2.new(4, 5))
			expect(byName.Tags.Value):toBe("one\0two\0")
		end)

		it("decodes a CFrame, CDATA and escaped text", function()
			local p = decoded([=[
				<CoordinateFrame name="CFrame"><X>1</X><Y>2</Y><Z>3</Z><R00>1</R00><R01>0</R01><R02>0</R02><R10>0</R10><R11>1</R11><R12>0</R12><R20>0</R20><R21>0</R21><R22>1</R22></CoordinateFrame>
				<ProtectedString name="Source"><![CDATA[print("</ProtectedString> & <b>")]]></ProtectedString>
				<string name="Mixed">a<![CDATA[<b>]]>c &lt;d&gt;</string>
			]=])
			expect(p[1].Value):toBe(CFrame.new(1, 2, 3, 1, 0, 0, 0, 1, 0, 0, 0, 1))
			expect(p[2].Value):toBe('print("</ProtectedString> & <b>")')
			expect(p[3].Value):toBe("a<b>c <d>")
		end)

		it("marks a literally empty body, and only that", function()
			local p = decoded('<BinaryString name="A"></BinaryString><BinaryString name="B"/><string name="C"> </string>')
			expect(p[1].Empty):toBe(true)
			expect(p[2].Empty):toBe(true)
			expect(p[3].Empty):toBeNil()
			expect(p[3].Value):toBe(" ")
		end)

		it("hands unknown types and bad values to the generic parser, keeping the node", function()
			local p = decoded([[
				<UDim2 name="Size"><XS>0.5</XS><XO>1</XO><YS>0.5</YS><YO>2</YO></UDim2>
				<int name="Bad">abc</int>
				<Vector3 name="OutOfOrder"><Z>3</Z><X>1</X><Y>2</Y></Vector3>
			]])
			for _, record in ipairs(p) do
				expect(record.Node ~= nil):toBe(true)
				expect(record.Value):toBeNil()
			end
			expect(p[1].Node.tag):toBe("UDim2")
			expect(p[2].Node.children[1].text):toBe("abc")
			-- and the handlers still produce the original results/messages
			local loaded = Lib.vLoader.validate(wrap(item("Folder", '<int name="Bad">abc</int>')))
			expect(loaded.Valid):toBe(false)
			expect(loaded.Errors[1].Message):toContain("expected a number, got 'abc'")
		end)

		it("gives fallback slices their real line numbers", function()
			local xml = wrap("\n\n" .. item("Folder", "\n\n<UDim2 name=\"Size\"><XS>0</XS><XO>0</XO><YS>0</YS><YO>0</YO></UDim2>"))
			local record = Scanner.read(xml).Items[1].Properties[1]
			expect(record.Line):toBe(5)
			expect(record.Node.line):toBe(5)
		end)

		it("reads items, nesting, SharedStrings and the optional prolog and BOM", function()
			local xml = '\239\187\191<?xml version="1.0" encoding="utf-8"?>\n'
				.. '<roblox xmlns:xmime="http://www.w3.org/2005/05/xmlmime" version="4">\n<Meta name="ExplicitAutoJoints">true</Meta>\n<External>null</External>\n'
				.. item("Folder", '<string name="Name">A</string>', item("Part", "") .. item("Part", "")) .. item("Folder", "")
				.. '<SharedStrings><SharedString md5="K1">cGF5bG9hZA==</SharedString></SharedStrings></roblox>\n'
			local model = Scanner.read(xml)
			expect(model ~= nil):toBe(true)
			expect(#model.Items):toBe(2)
			expect(#model.Items[1].Children):toBe(2)
			expect(model.SharedStrings.Values.K1):toBe("payload")
			expect(model.Version):toBe("4")
		end)
	end)

	describe("declines anything outside the canonical form", function()
		local cases = {
			["a comment"] = wrap("<!-- hi -->" .. item("Folder", "")),
			["a comment inside properties"] = wrap(item("Folder", '<!-- x --><string name="Name">A</string>')),
			["single-quoted attributes"] = "<roblox version='4'>" .. item("Folder", "") .. "</roblox>",
			["a repeated attribute"] = '<roblox version="4"><Item class="A" class="B" referent="R"></Item></roblox>',
			["an entity in an attribute"] = '<roblox version="4"><Item class="A&amp;B" referent="R"></Item></roblox>',
			["two <Properties> elements"] = '<roblox version="4"><Item class="A" referent="R"><Properties></Properties><Properties></Properties></Item></roblox>',
			["an unknown child of an item"] = '<roblox version="4"><Item class="A" referent="R"><Foo/></Item></roblox>',
			["text between items"] = wrap(item("Folder", "") .. "stray text" .. item("Folder", "")),
			["a mismatched closing tag"] = wrap(item("Folder", '<string name="Name">A</strong>')),
			["a property without a name"] = wrap(item("Folder", "<string>A</string>")),
			["an unclosed item"] = '<roblox version="4"><Item class="A" referent="R"><Properties></Properties>',
			["an unclosed root"] = '<roblox version="4">' .. item("Folder", ""),
			["content after the root"] = wrap(item("Folder", "")) .. "<extra/>",
			["a DOCTYPE"] = "<!DOCTYPE roblox>" .. wrap(item("Folder", "")),
			["an empty root"] = '<roblox version="4"/>',
			["a form feed as whitespace"] = '<roblox version="4">\f' .. item("Folder", "") .. "</roblox>",
			["a body with an unclosed child element"] = wrap(item("Folder", '<Vector3 name="v"><X>1<Y>2</Y></Vector3>')),
			["not RBXMX at all"] = "just some text",
			["an empty string"] = "",
		}
		for name, xml in pairs(cases) do
			it(name, function()
				expect(Scanner.read(xml)):toBeNil()
			end)
		end

		it("accepts a well-formed document whose value is invalid and reports it when decoding", function()
			local xml = wrap(item("Vector3Value", '<Vector3 name="Value"><X>1</X><Y>2</Y></Vector3>'))
			expect(Scanner.read(xml) ~= nil):toBe(true)
			local result = Lib.vLoader.validate(xml)
			expect(result.Valid):toBe(false)
			expect(result.Errors[1].Message):toContain("Z")
		end)

		it("so malformed documents still fail with the original error", function()
			local bad = wrap(item("Folder", '<string name="Name">A</strong>'))
			local message = expect(function() Lib.vLoader.load(bad) end):toThrow("[vLoader]")
			expect(message):toContain("XML error")
			expect(Lib.vLoader.validate(bad).Valid):toBe(false)
		end)

		it("not a string", function()
			expect(Scanner.read(nil)):toBeNil()
			expect(Scanner.read(5)):toBeNil()
		end)
	end)

	describe("when it is used", function()
		local xml = wrap(item("StringValue", '<string name="Value">x</string>'))

		it("load and validate use it, parse keeps the DOM", function()
			expect(Lib.vLoader.parseXML(xml).Root.tag):toBe("roblox")
			expect(Lib.vLoader.parseXML(xml).Items[1].Properties[1].Node ~= nil):toBe(true)
			expect(select(2, Lib.vLoader.load(xml)).Success):toBe(true)
		end)

		it("a custom registry bypasses it so custom handlers still receive nodes", function()
			local registry = Lib.vLoader.createRegistry()
			local seen
			registry:register("string", function(node) seen = node.tag; return "custom" end, true)
			local roots = Lib.vLoader.load(xml, { Registry = registry })
			expect(seen):toBe("string")
			expect(roots[1].Value):toBe("custom")
		end)

		it("XmlFastPath = false forces the generic parser, with the same result", function()
			local FP = require(script.Parent.Parent.Helpers.XmlFingerprint)
			local data = Lib.xmlFixture("three-nested-folders")
			Lib.Mock.newWorld()
			local fast = FP.tree(Lib.vLoader.load(data, { WaitInterval = 0 }))
			Lib.Mock.newWorld()
			local slow = FP.tree(Lib.vLoader.load(data, { WaitInterval = 0, XmlFastPath = false }))
			expect(fast):toBe(slow)
			expect(function() Lib.vLoader.load(xml, { XmlFastPath = "yes" }) end):toThrow("option 'XmlFastPath' must be a boolean")
		end)
	end)

	describe("mutation fuzz: accepted implies identical", function()
		local function nextRandomFactory(seed)
			return function(n)
				seed = (seed * 1103515245 + 12345) % 2147483648
				return seed % n + 1
			end
		end

		local function mutate(text: string, random)
			local kind = random(7)
			local position = random(#text)
			if kind == 1 then -- overwrite a byte
				return string.sub(text, 1, position - 1) .. string.char(random(256) - 1) .. string.sub(text, position + 1)
			elseif kind == 2 then -- delete a span
				return string.sub(text, 1, position - 1) .. string.sub(text, position + random(12))
			elseif kind == 3 then -- truncate
				return string.sub(text, 1, position)
			elseif kind == 4 then -- duplicate a span
				local span = string.sub(text, position, position + random(40))
				return string.sub(text, 1, position) .. span .. string.sub(text, position + 1)
			elseif kind == 5 then -- swap in markup characters
				local chars = { "<", ">", "&", '"', "'", "/", "!", "]" }
				return string.sub(text, 1, position - 1) .. chars[random(#chars)] .. string.sub(text, position + 1)
			elseif kind == 6 then -- insert a tag
				local tags = { "<X>", "</X>", "<!-- c -->", "<![CDATA[", "]]>", "<Item>", "</Item>", "<Properties>", "</Properties>" }
				return string.sub(text, 1, position) .. tags[random(#tags)] .. string.sub(text, position + 1)
			end
			return string.sub(text, 1, position - 1) .. string.sub(text, position + 1) -- delete a byte
		end

		it("never accepts something the generic parser rejects or reads differently", function()
			local random = nextRandomFactory(20260101)
			local accepted, declined = 0, 0
			for _, name in ipairs({ "three-nested-folders", "default-inserted-part", "three-vector3values", "cframe-special-cases", "ref-adjacent", "sharedstring", "tags", "faces", "font", "attributes" }) do
				local original = Lib.xmlFixture(name)
				for _ = 1, 90 do
					local mutated = original
					for _ = 1, random(3) do
						mutated = mutate(mutated, random)
					end
					local diff = differences(mutated)
					if diff == nil then
						declined += 1
					else
						accepted += 1
						if #diff > 0 then
							error({ AssertionFailure = true, Message = "scanner and generic parser disagree (" .. name .. "): " .. diff[1] }, 0)
						end
					end
				end
			end
			expect(accepted > 20):toBe(true) -- the fuzz does exercise accepted documents
			expect(declined > 100):toBe(true) -- and many rejected ones
		end)
	end)
end)
