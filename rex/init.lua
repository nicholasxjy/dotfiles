local prefix = "ctrl+a>"

local config_dir = "/Users/nick/.config/rex/"
do
	local source = debug and debug.getinfo and debug.getinfo(1, "S").source
	if type(source) == "string" and source:sub(1, 1) == "@" then
		config_dir = source:sub(2):match("^(.*/)") or ""
	end
end

local function load_module(name)
	return dofile(config_dir .. "modules/" .. name .. ".lua")
end

-- Tabs.
rex.bind("alt+t", "client.tab.new")
rex.bind("alt+h", "client.tab.previous")
rex.bind("alt+l", "client.tab.next")
rex.bind("alt+k", "client.tab.previous")
rex.bind("alt+j", "client.tab.next")

-- Close the focused pane, or the selected tab when no pane is focused.
rex.bind("alt+x", "client.close")

-- Panes: vertical divider creates a pane on the right; horizontal below.
rex.bind("alt+n", "pane.split", { direction = "right" })
rex.bind("alt+d", "pane.split", { direction = "down" })

-- Pickers: project sessions & git worktrees.
local session_common = load_module("session_common")
load_module("worktree_picker").setup(session_common)
load_module("project_sessions").setup(session_common)

rex.bind(prefix .. "o", "project_sessions")
rex.bind("alt+w", "worktree_picker")

-- Workspaces -> sessions.
rex.bind("alt+s", "session.switch")
rex.bind(prefix .. "shift+n", "session.new")
rex.bind(prefix .. "shift+r", "session.rename")
rex.bind(prefix .. "shift+d", "session.close")
rex.bind("shift+cmd+d", "session.close")
rex.bind("ctrl+alt+k", "session.previous")
rex.bind("ctrl+alt+j", "session.next")

rex.bind("cmd+k", "client.palette.toggle")
rex.bind(prefix .. "r", "client.config.reload")

local VALID_DIRECTIONS = { left = true, right = true, up = true, down = true }
local EDGE_EPS = 1e-6

local function find_active_window(view)
	if type(view) ~= "table" or view.active_window_id == nil then
		return nil
	end
	for _, window in ipairs(view.windows or {}) do
		if window.window_id == view.active_window_id then
			return window
		end
	end
	return nil
end

local function find_block_rect(node, block_id)
	if type(node) ~= "table" then
		return nil
	end
	if node.block_id == block_id then
		return node.rect
	end
	local split = node.split
	if type(split) == "table" then
		return find_block_rect(split.before, block_id) or find_block_rect(split.after, block_id)
	end
	return nil
end

local function at_layer_edge(rect, bounds, direction)
	if type(rect) ~= "table" or #rect < 4 then
		return false
	end
	local bx, by, bw, bh = 0, 0, 1, 1
	if type(bounds) == "table" and #bounds >= 4 then
		bx, by, bw, bh = bounds[1], bounds[2], bounds[3], bounds[4]
	end
	local x, y, w, h = rect[1], rect[2], rect[3], rect[4]
	if direction == "left" then
		return x <= bx + EDGE_EPS
	elseif direction == "right" then
		return (x + w) >= (bx + bw - EDGE_EPS)
	elseif direction == "up" then
		return y <= by + EDGE_EPS
	elseif direction == "down" then
		return (y + h) >= (by + bh - EDGE_EPS)
	end
	return false
end

local function can_move_in_window(window, block_id, direction)
	if window.zoomed_block_id == block_id then
		return false
	end
	local layers = window.layers
	if type(layers) ~= "table" or #layers == 0 then
		return true
	end
	local visible_blocks = 0
	local has_visible_floating = false
	local tiled_layer = nil
	for _, layer in ipairs(layers) do
		if layer.state ~= "minimized" then
			local count = #(layer.blocks or {})
			visible_blocks = visible_blocks + count
			if layer.kind == "tiled" then
				tiled_layer = layer
			elseif count > 0 then
				has_visible_floating = true
			end
		end
	end
	if visible_blocks <= 1 then
		return false
	end
	if not has_visible_floating and tiled_layer and tiled_layer.layout then
		local rect = find_block_rect(tiled_layer.layout, block_id)
		if rect and at_layer_edge(rect, tiled_layer.bounds, direction) then
			return false
		end
	end
	return true
end

-- Focus a neighbor; pass the original key through when focus cannot move.
local function focus_or_passthrough(direction)
	assert(VALID_DIRECTIONS[direction], "Invalid focus direction: " .. tostring(direction))
	return function(ctx)
		if type(ctx) ~= "table" or not ctx.session_id or not ctx.block_id then
			return false
		end
		local view = rex.session.view({ session_id = ctx.session_id })
		local active_window = find_active_window(view)
		if not active_window or active_window.focused_block_id ~= ctx.block_id then
			return false
		end
		if not can_move_in_window(active_window, ctx.block_id, direction) then
			return false
		end

		-- The session revision only advances when focus actually moved.
		local result = rex.session.focus_direction({
			session_id = ctx.session_id,
			direction = direction,
			wrap = false,
		})
		if type(result) ~= "table" or type(result.revision) ~= "number" or type(view.revision) ~= "number" then
			return false
		end
		if result.revision <= view.revision then
			return false
		end
		if result.revision > view.revision + 1 then
			local after = rex.session.view({ session_id = ctx.session_id })
			local after_window = find_active_window(after)
			return after_window ~= nil and after_window.focused_block_id ~= ctx.block_id
		end
		return true
	end
end

rex.bind("ctrl+h", focus_or_passthrough("left"))
rex.bind("ctrl+j", focus_or_passthrough("down"))
rex.bind("ctrl+k", focus_or_passthrough("up"))
rex.bind("ctrl+l", focus_or_passthrough("right"))

rex.bind(prefix .. "ctrl+a", "pane.send_key", { key = "ctrl+a" })

-- >>> leaf >>>
-- Managed by `leaf rex install`; `leaf rex uninstall` removes it.
-- plugin: 8468371fdc7c964f
dofile("/Users/nick/.config/rex/plugins/leaf/init.lua").setup({ bin = { "/opt/homebrew/bin/leaf" } })
-- open: idle
-- <<< leaf <<<
