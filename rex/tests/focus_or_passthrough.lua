-- Run from the Rex config directory: rex do ./tests/focus_or_passthrough.lua
local bindings = {}
local view_queue = {}
local focus_calls = {}
local view_calls = {}
local next_focus_result = nil

local mock = {
	layout = rex and rex.layout or { block = function(spec) return { block = spec } end },
	json = rex and rex.json or {},
}

function mock.exec()
	return { ok = false, code = 1, stdout = "", stderr = "" }
end

function mock.action() end

function mock.bind(key, target)
	bindings[key] = target
end

mock.session = {
	view = function(args)
		table.insert(view_calls, args)
		return table.remove(view_queue, 1)
	end,
	focus_direction = function(args)
		table.insert(focus_calls, args)
		if type(next_focus_result) == "function" then
			return next_focus_result(args)
		end
		return next_focus_result
	end,
}

local env = setmetatable({ rex = mock }, { __index = _G })
env.dofile = function(path)
	return setfenv(assert(loadfile(path)), env)()
end
env.dofile("init.lua")

local handlers = {
	left = assert(type(bindings["ctrl+h"]) == "function" and bindings["ctrl+h"], "ctrl+h must bind a handler"),
	down = assert(type(bindings["ctrl+j"]) == "function" and bindings["ctrl+j"], "ctrl+j must bind a handler"),
	up = assert(type(bindings["ctrl+k"]) == "function" and bindings["ctrl+k"], "ctrl+k must bind a handler"),
	right = assert(type(bindings["ctrl+l"]) == "function" and bindings["ctrl+l"], "ctrl+l must bind a handler"),
}

local function reset(views, focus_result)
	view_calls = {}
	focus_calls = {}
	view_queue = views or {}
	next_focus_result = focus_result
end

-- 1. Nil or incomplete ctx returns false with 0 RPC calls.
for _, bad_ctx in ipairs({ nil, {}, { session_id = "s1" }, { block_id = "b1" } }) do
	reset({}, nil)
	assert(handlers.left(bad_ctx) == false, "incomplete ctx must pass through")
	assert(#view_calls == 0 and #focus_calls == 0, "incomplete ctx must not invoke session RPCs")
end

-- 2. Nil active_window_id or mismatched focused_block_id returns false without focus_direction.
reset({ { revision = 1, active_window_id = nil, windows = { { window_id = "w1", focused_block_id = nil } } } })
assert(handlers.right({ session_id = "s1", block_id = "b1" }) == false)
assert(#view_calls == 1 and view_calls[1].session_id == "s1" and #focus_calls == 0)

reset({ { revision = 1, active_window_id = "w1", windows = { { window_id = "w1", focused_block_id = "b2" } } } })
assert(handlers.right({ session_id = "s1", block_id = "b1" }) == false)
assert(#view_calls == 1 and #focus_calls == 0)

-- 3. Single visible block (including when floating layer is minimized) skips focus_direction.
reset({
	{
		revision = 5,
		active_window_id = "w1",
		windows = {
			{
				window_id = "w1",
				focused_block_id = "b1",
				layers = {
					{
						layer_id = "l1",
						kind = "tiled",
						bounds = { 0, 0, 1, 1 },
						layout = { rect = { 0, 0, 1, 1 }, block_id = "b1" },
						blocks = { { block_id = "b1" } },
					},
					{
						layer_id = "l2",
						kind = "floating",
						state = "minimized",
						bounds = { 0.2, 0.2, 0.6, 0.6 },
						layout = { rect = { 0.2, 0.2, 0.6, 0.6 }, block_id = "b_min" },
						blocks = { { block_id = "b_min" } },
					},
				},
			},
		},
	},
})
assert(handlers.left({ session_id = "s1", block_id = "b1" }) == false)
assert(#view_calls == 1 and #focus_calls == 0, "single visible pane must skip focus_direction")

-- 4. Zoomed focused block passes through instead of accidentally unzooming.
reset({
	{
		revision = 6,
		active_window_id = "w1",
		windows = {
			{
				window_id = "w1",
				focused_block_id = "b1",
				zoomed_block_id = "b1",
				layers = {
					{
						layer_id = "l1",
						kind = "tiled",
						bounds = { 0, 0, 1, 1 },
						layout = {
							rect = { 0, 0, 1, 1 },
							split = {
								split_id = "sp1",
								direction = "horizontal",
								ratio = 0.5,
								before = { rect = { 0, 0, 0.5, 1 }, block_id = "b1" },
								after = { rect = { 0.5, 0, 0.5, 1 }, block_id = "b2" },
							},
						},
						blocks = { { block_id = "b1" }, { block_id = "b2" } },
					},
				},
			},
		},
	},
})
assert(handlers.right({ session_id = "s1", block_id = "b1" }) == false)
assert(#view_calls == 1 and #focus_calls == 0, "zoomed pane must pass through without unzooming")

-- 5. Horizontal 2-pane split: outer edges skip focus_direction; inward moves focus and returns true.
local function split_view(rev, focused)
	return {
		revision = rev,
		active_window_id = "w1",
		windows = {
			{
				window_id = "w1",
				focused_block_id = focused,
				layers = {
					{
						layer_id = "l1",
						kind = "tiled",
						bounds = { 0, 0, 1, 1 },
						layout = {
							rect = { 0, 0, 1, 1 },
							split = {
								split_id = "sp1",
								direction = "horizontal",
								ratio = 0.5,
								before = { rect = { 0, 0, 0.5, 1 }, block_id = "b_left" },
								after = { rect = { 0.5, 0, 0.5, 1 }, block_id = "b_right" },
							},
						},
						blocks = { { block_id = "b_left" }, { block_id = "b_right" } },
					},
				},
			},
		},
	}
end

for _, dir in ipairs({ "left", "up", "down" }) do
	reset({ split_view(10, "b_left") })
	assert(handlers[dir]({ session_id = "s1", block_id = "b_left" }) == false)
	assert(#focus_calls == 0, "left pane edge " .. dir .. " must skip focus_direction")
end

for _, dir in ipairs({ "right", "up", "down" }) do
	reset({ split_view(10, "b_right") })
	assert(handlers[dir]({ session_id = "s1", block_id = "b_right" }) == false)
	assert(#focus_calls == 0, "right pane edge " .. dir .. " must skip focus_direction")
end

reset({ split_view(10, "b_left") }, { revision = 11 })
assert(handlers.right({ session_id = "s1", block_id = "b_left" }) == true)
assert(#focus_calls == 1 and focus_calls[1].session_id == "s1" and focus_calls[1].direction == "right" and focus_calls[1].wrap == false)

reset({ split_view(11, "b_right") }, { revision = 12 })
assert(handlers.left({ session_id = "s1", block_id = "b_right" }) == true)
assert(#focus_calls == 1 and focus_calls[1].session_id == "s1" and focus_calls[1].direction == "left" and focus_calls[1].wrap == false)

-- 6. Visible floating layer delegates even from tiled edge; returns true on advance, false when unchanged.
local function floating_view(rev)
	return {
		revision = rev,
		active_window_id = "w1",
		windows = {
			{
				window_id = "w1",
				focused_block_id = "b_tiled",
				layers = {
					{
						layer_id = "l1",
						kind = "tiled",
						bounds = { 0, 0, 1, 1 },
						layout = { rect = { 0, 0, 1, 1 }, block_id = "b_tiled" },
						blocks = { { block_id = "b_tiled" } },
					},
					{
						layer_id = "l2",
						kind = "floating",
						bounds = { 0.2, 0.2, 0.6, 0.6 },
						layout = { rect = { 0.2, 0.2, 0.6, 0.6 }, block_id = "b_float" },
						blocks = { { block_id = "b_float" } },
					},
				},
			},
		},
	}
end

reset({ floating_view(20) }, { revision = 21 })
assert(handlers.up({ session_id = "s1", block_id = "b_tiled" }) == true)
assert(#focus_calls == 1)

reset({ floating_view(21) }, { revision = 21 })
assert(handlers.left({ session_id = "s1", block_id = "b_tiled" }) == false)
assert(#focus_calls == 1)

-- 7. Minimal view without layers delegates to focus_direction.
reset({ { revision = 30, active_window_id = "w1", windows = { { window_id = "w1", focused_block_id = "b1" } } } }, { revision = 31 })
assert(handlers.down({ session_id = "s1", block_id = "b1" }) == true)
assert(#focus_calls == 1)

-- 8. Nil or missing revision from focus_direction returns false.
reset({ { revision = 30, active_window_id = "w1", windows = { { window_id = "w1", focused_block_id = "b1" } } } }, nil)
assert(handlers.down({ session_id = "s1", block_id = "b1" }) == false)

reset({ { revision = 30, active_window_id = "w1", windows = { { window_id = "w1", focused_block_id = "b1" } } } }, {})
assert(handlers.down({ session_id = "s1", block_id = "b1" }) == false)

-- 9. Concurrent revision jump (> +1) verifies actual focused_block_id change.
reset({ split_view(40, "b_left"), split_view(42, "b_left") }, { revision = 42 })
assert(handlers.up({ session_id = "s1", block_id = "b_left" }) == false) -- edge check already skips

reset({
	{ revision = 40, active_window_id = "w1", windows = { { window_id = "w1", focused_block_id = "b_left" } } },
	{ revision = 42, active_window_id = "w1", windows = { { window_id = "w1", focused_block_id = "b_left" } } },
}, { revision = 42 })
assert(handlers.right({ session_id = "s1", block_id = "b_left" }) == false, "unchanged focus during concurrent revision jump must pass through")
assert(#view_calls == 2 and #focus_calls == 1)

reset({
	{ revision = 40, active_window_id = "w1", windows = { { window_id = "w1", focused_block_id = "b_left" } } },
	{ revision = 42, active_window_id = "w1", windows = { { window_id = "w1", focused_block_id = "b_right" } } },
}, { revision = 42 })
assert(handlers.right({ session_id = "s1", block_id = "b_left" }) == true, "changed focus during concurrent revision jump must return true")
assert(#view_calls == 2 and #focus_calls == 1)

return "focus_or_passthrough regression passed"
