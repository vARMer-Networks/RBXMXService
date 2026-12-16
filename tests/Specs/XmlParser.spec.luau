--!nonstrict
-- The XML parser's output must not change. These inputs (whitespace, comments,
-- CDATA, names, attributes and malformed documents) were run through the parser
-- *before* it was optimized; the fingerprint of the resulting DOM - or of the
-- error message - was recorded and must still match.
local T = require(script.Parent.Parent.Framework)
local Lib = require(script.Parent.Parent.Helpers.Lib)
local XMLParser = require(Lib.Root.XML.Parser)
local Node = require(Lib.Root.XML.Node)
local describe, it, expect = T.describe, T.it, T.expect

local function fnv(text)
	local hash = 2166136261
	for i = 1, #text do
		hash = bit32.bxor(hash, string.byte(text, i))
		local hi, lo = bit32.rshift(hash, 16), bit32.band(hash, 0xFFFF)
		hash = (lo * 16777619 + bit32.lshift(bit32.band(hi * 16777619, 0xFFFF), 16)) % 4294967296
	end
	return hash
end

local function dump(node, out)
	local keys = {}
	for k in pairs(node.attrs) do table.insert(keys, k) end
	table.sort(keys)
	local parts = { tostring(node.tag), "@" .. tostring(node.line), tostring(node.text), tostring(node.cdata) }
	for _, k in ipairs(keys) do table.insert(parts, k .. "=" .. node.attrs[k]) end
	table.insert(out, table.concat(parts, "|") .. "(" .. #node.children)
	for _, c in ipairs(node.children) do dump(c, out) end
	table.insert(out, ")")
end

local cases = {
	'<a>  <b/>  text <![CDATA[ ]]>  <c> </c>  </a>',
	'<a> </a>', '<a>\n</a>', '<a> x </a>', '<a><b>1</b>  <c/>\n\t<d>  </d> trailing </a>',
	'<a>   <!-- c -->   <b/>   <!-- c -->   </a>', '<a>  <![CDATA[   ]]>  <b/> </a>', '<a x="1" y="&amp;"><b/></a>',
	'<a b="1" c>', '<a b=1>', '<1a/>', '<a:b-c.d_e x:y="1"/>', '<a  b = "1"  />', '<a\n b="1"\n/>', '<a></a >', '<a></ a>',
	'< a/>', '<a b="1"b="2"/>', "<a b='x' b=\"y\"/>", '<a><b></a>', '<a b="1"', '<a/ >', '<\195\169/>', '<a$/>', '<a b="1" />',
	'<a\tb="1"\r\n\tc="2"/>', '<a b = \'q\' >t</a>', '<a-b/>', '<_a/>', '<:a/>', '<a.b/>', '<a b/>', '<a =/>', '<a  ', '<a', '<', '<a b="1" c="2" d="3"/ >',
}
local expected = {
	{ "6d33d293", 120 },
	{ "f603e702", 53 },
	{ "849bee5c", 53 },
	{ "3f6763ea", 55 },
	{ "4cb09fc4", 138 },
	{ "f319cbde", 53 },
	{ "20d4dd7a", 71 },
	{ "68f08c60", 61 },
	{ "7be1e8ef", 47 },
	{ "2df99543", 55 },
	{ "56a3e50a", 37 },
	{ "b452d6f4", 52 },
	{ "51f2f811", 42 },
	{ "51f2f811", 42 },
	{ "331ab131", 38 },
	{ "83112386", 42 },
	{ "56a3e50a", 37 },
	{ "6dac9eb3", 44 },
	{ "6dac9eb3", 44 },
	{ "0e64e8ea", 96 },
	{ "e7b88f65", 42 },
	{ "d66c0236", 43 },
	{ "56a3e50a", 37 },
	{ "d66c0236", 43 },
	{ "51f2f811", 42 },
	{ "52de2b83", 46 },
	{ "0fd233ce", 57 },
	{ "fdbba7cc", 40 },
	{ "7dcca50a", 39 },
	{ "985435f9", 39 },
	{ "f70982e1", 40 },
	{ "2d733980", 47 },
	{ "d66c0236", 43 },
	{ "e7b88f65", 42 },
	{ "e7b88f65", 42 },
	{ "56a3e50a", 37 },
	{ "d66c0236", 43 },
}

describe("XML parser output is unchanged", function()
	for index, source in ipairs(cases) do
		it(string.format("case %d: %s", index, string.gsub(string.sub(source, 1, 40), "[\n\t\r]", " ")), function()
			local document, err = XMLParser.parse(source)
			local out = {}
			if document then dump(document, out) else out = { err } end
			local text = table.concat(out)
			expect(string.format("%08x", fnv(text))):toBe(expected[index][1])
			expect(#text):toBe(expected[index][2])
		end)
	end

	it("drops formatting whitespace but keeps significant whitespace", function()
		local doc = XMLParser.parse('<a>  <b/>  <c> </c>  </a>')
		local a = doc.children[1]
		expect(#a.children):toBe(2) -- <b/> and <c>; the blanks around them are gone
		expect(Node.rawText(a.children[2])):toBe(" ") -- whitespace-only content of a leaf stays
		local cdata = XMLParser.parse('<a>  <![CDATA[   ]]>  <b/> </a>').children[1]
		expect(cdata.children[1].cdata):toBe(true) -- CDATA is never stripped
	end)

	it("shares frozen empty tables for text nodes and attribute-less elements", function()
		local doc = XMLParser.parse('<a><b>text</b><c x="1"/></a>')
		local a = doc.children[1]
		local b, c = a.children[1], a.children[2]
		expect(b.attrs == Node.EMPTY_ATTRS):toBe(true)
		expect(b.children[1].attrs == Node.EMPTY_ATTRS):toBe(true)
		expect(b.children[1].children == Node.EMPTY_CHILDREN):toBe(true)
		expect(c.attrs.x):toBe("1")
		expect(c.attrs == Node.EMPTY_ATTRS):toBe(false)
		expect(table.isfrozen(Node.EMPTY_ATTRS)):toBe(true)
		expect(function() Node.EMPTY_CHILDREN[1] = {} end):toThrow()
	end)

	it("Node.rawText keeps its semantics", function()
		local doc = XMLParser.parse('<a></a>')
		expect(Node.rawText(doc.children[1])):toBe("")
		expect(Node.rawText(XMLParser.parse("<a>x</a>").children[1])):toBe("x")
		expect(Node.rawText(XMLParser.parse("<a><b/></a>").children[1])):toBe("")
		expect(Node.rawText(XMLParser.parse("<a>x<!-- c -->y</a>").children[1])):toBe("xy")
	end)
end)
