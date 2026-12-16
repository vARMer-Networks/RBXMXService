--!strict
-- XML node shape + query helpers. Nodes are plain tables so they are cheap to
-- build and easy to inspect from `vLoader.parse`.

export type Node = {
	tag: string?,         -- nil for text nodes
	attrs: {[string]: string},
	children: {Node},
	text: string?,        -- only set on text nodes
	cdata: boolean?,      -- true when a text node came from a CDATA section
	line: number?,        -- 1-based source line, for diagnostics
}

local Node = {}

-- Text nodes and attribute-less elements are the bulk of a large document and
-- would each own two empty tables. Nothing mutates these, so they are shared
-- (and frozen to keep it that way).
Node.EMPTY_ATTRS = (table.freeze({}) :: any) :: {[string]: string}
Node.EMPTY_CHILDREN = (table.freeze({}) :: any) :: {Node}

function Node.element(tag: string, attrs: {[string]: string}?, line: number?): Node
	return { tag = tag, attrs = attrs or Node.EMPTY_ATTRS, children = {}, line = line }
end

function Node.text(text: string, line: number?): Node
	return { tag = nil, attrs = Node.EMPTY_ATTRS, children = Node.EMPTY_CHILDREN, text = text, line = line }
end

function Node.isText(node: Node): boolean
	return node.tag == nil
end

function Node.firstChild(node: Node, tag: string): Node?
	for _, child in ipairs(node.children) do
		if child.tag == tag then
			return child
		end
	end
	return nil
end

function Node.childrenWithTag(node: Node, tag: string): {Node}
	local out = {}
	for _, child in ipairs(node.children) do
		if child.tag == tag then
			table.insert(out, child)
		end
	end
	return out
end

-- Concatenated text of all direct text children (character data + CDATA),
-- exactly as written - no trimming.
function Node.rawText(node: Node): string
	local children = node.children
	local count = #children
	-- Nearly every value element holds exactly one text node: no table, no concat.
	if count == 0 then
		return ""
	elseif count == 1 then
		local only = children[1]
		if only.tag == nil and only.text then
			return only.text
		end
		return ""
	end
	local parts = {}
	for _, child in ipairs(children) do
		if child.tag == nil and child.text then
			table.insert(parts, child.text)
		end
	end
	return table.concat(parts)
end

function Node.trimmedText(node: Node): string
	return (string.gsub(Node.rawText(node), "^%s*(.-)%s*$", "%1"))
end

-- Trimmed text of the first child with the given tag, or nil if absent.
function Node.childText(node: Node, tag: string): string?
	local child = Node.firstChild(node, tag)
	if child then
		return Node.trimmedText(child)
	end
	return nil
end

return Node
