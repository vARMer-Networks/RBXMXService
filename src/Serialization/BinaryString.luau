--!strict
-- BinaryString payloads are Base64 (whitespace/line wrapped) in RBXMX.

local Base64 = require(script.Parent.Base64)
local Node = require(script.Parent.Parent.XML.Node)

local BinaryString = {}

function BinaryString.decode(node: Node.Node): (string?, string?)
	local decoded, err = Base64.decode(Node.rawText(node))
	if decoded == nil then
		return nil, "invalid Base64 payload: " .. (err or "unknown error")
	end
	return decoded, nil
end

return BinaryString
