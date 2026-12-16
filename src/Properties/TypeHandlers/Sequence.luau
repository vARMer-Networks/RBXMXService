--!nonstrict
-- NumberSequence, ColorSequence, NumberRange.
--
-- Text form (what Studio writes): NumberSequence = "time value envelope"
-- triples, ColorSequence = "time r g b a" groups (alpha unused). The older
-- <Keypoint> child form is also read. Keypoints must be ascending, start at 0
-- and end at 1, and there must be at least two; anything else is reported as
-- malformed rather than replaced with an invented default.

local Node = require(script.Parent.Parent.Parent.XML.Node)
local Fields = require(script.Parent.Parent.Parent.Utilities.Fields)
local Values = require(script.Parent.Parent.Parent.Serialization.Values)

local Sequence = {}

local function hasKeypointChildren(node)
	return Node.firstChild(node, "Keypoint") ~= nil
end

function Sequence.register(registry)
	registry:register("NumberSequence", function(node)
		local rows = {}
		if hasKeypointChildren(node) then
			for _, kp in ipairs(Node.childrenWithTag(node, "Keypoint")) do
				local v, err = Fields.numbers(kp, { "Time", "Value" })
				if not v then return nil, "keypoint: " .. err end
				local envelope = 0
				if Node.firstChild(kp, "Envelope") then
					local e, eerr = Fields.number(kp, "Envelope")
					if not e then return nil, "keypoint: " .. eerr end
					envelope = e
				end
				table.insert(rows, { v[1], v[2], envelope })
			end
		else
			local nums, err = Fields.numberList(node)
			if not nums then return nil, err end
			if #nums % 3 ~= 0 then
				return nil, "NumberSequence data must be groups of 3 numbers (time value envelope), got " .. #nums
			end
			for i = 1, #nums, 3 do
				table.insert(rows, { nums[i], nums[i + 1], nums[i + 2] })
			end
		end
		return Values.numberSequence(rows)
	end)

	registry:register("ColorSequence", function(node)
		local rows = {}
		if hasKeypointChildren(node) then
			for _, kp in ipairs(Node.childrenWithTag(node, "Keypoint")) do
				local v, err = Fields.numbers(kp, { "Time", "R", "G", "B" })
				if not v then return nil, "keypoint: " .. err end
				table.insert(rows, v)
			end
		else
			local nums, err = Fields.numberList(node)
			if not nums then return nil, err end
			if #nums % 5 ~= 0 then
				return nil, "ColorSequence data must be groups of 5 numbers (time r g b a), got " .. #nums
			end
			for i = 1, #nums, 5 do
				table.insert(rows, { nums[i], nums[i + 1], nums[i + 2], nums[i + 3] })
			end
		end
		return Values.colorSequence(rows)
	end)

	registry:register("NumberRange", function(node)
		local minNode, maxNode = Node.firstChild(node, "min"), Node.firstChild(node, "max")
		local minv, maxv
		if minNode and maxNode then
			minv = Fields.parseNumber(Node.rawText(minNode))
			maxv = Fields.parseNumber(Node.rawText(maxNode))
		else
			local nums, err = Fields.numberList(node)
			if not nums then return nil, err end
			if #nums < 2 then
				return nil, "NumberRange needs a minimum and a maximum"
			end
			minv, maxv = nums[1], nums[2]
		end
		if minv == nil or maxv == nil then
			return nil, "NumberRange bounds must be numbers"
		end
		return Values.numberRange(minv, maxv)
	end)
end

return Sequence
