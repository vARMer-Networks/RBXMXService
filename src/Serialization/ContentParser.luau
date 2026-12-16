--!nonstrict
-- Parses Content / ContentId property nodes.
--
-- Known shapes:
--   legacy (pre-release 645) <Content><url>rbxassetid://1</url></Content>
--   (also <uri> in older files)  and <Content><null></null></Content>
--   modern  <Content><uri>rbxassetid://1</uri></Content>, <null/> for none
--   <Content><Ref>..</Ref></Content> / <Object> = Content.fromObject, which
--   references a live object (e.g. EditableImage) and cannot be rebuilt here.
--
-- Result is a descriptor, not a Roblox value, because the right Roblox
-- representation (string vs Content) depends on the target property. See
-- ContentParser.toValue / PropertyAssigner.

local Node = require(script.Parent.Parent.XML.Node)

local ContentParser = {}

export type Descriptor = { Kind: "None" | "Uri", Uri: string? }

function ContentParser.parse(node: Node.Node): (Descriptor?, string?)
	local element: Node.Node? = nil
	for _, child in ipairs(node.children) do
		if child.tag ~= nil then
			element = child
			break
		end
	end
	if not element then
		-- text directly inside the property (very old files)
		local text = Node.trimmedText(node)
		if text == "" then
			return { Kind = "None" }, nil
		end
		return { Kind = "Uri", Uri = text }, nil
	end
	local tag = element.tag
	if tag == "null" then
		return { Kind = "None" }, nil
	elseif tag == "url" or tag == "uri" then
		local uri = Node.trimmedText(element)
		if uri == "" then
			return { Kind = "None" }, nil
		end
		return { Kind = "Uri", Uri = uri }, nil
	elseif tag == "Ref" or tag == "Object" then
		return nil, "Content.fromObject references are not supported (object-backed content cannot be reconstructed from XML)"
	end
	return nil, "unrecognised Content child element <" .. tostring(tag) .. ">"
end

-- Converts a descriptor to a plain string ("" for none).
function ContentParser.toString(descriptor: Descriptor): string
	return descriptor.Uri or ""
end

-- Converts a descriptor to a Roblox Content value; nil when the Content
-- datatype is unavailable in this environment.
function ContentParser.toContent(descriptor: Descriptor)
	if Content == nil then
		return nil
	end
	if descriptor.Kind == "None" then
		return Content.none
	end
	return Content.fromUri(descriptor.Uri)
end

return ContentParser
