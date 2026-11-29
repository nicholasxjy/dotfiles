-- Run with: rex do ./session_cwd_label.lua --all
local known = {}
local home = os.getenv("HOME")

local function session_state(id)
	if not known[id] then known[id] = { paths = {} } end
	return known[id]
end

local function directory(pwd)
	if type(pwd) ~= "string" then return end
	if pwd:sub(1, 7) == "file://" then
		pwd = pwd:match("^file://[^/]*(/.*)$")
		if not pwd then return end
		pwd = pwd:gsub("%%(%x%x)", function(hex) return string.char(tonumber(hex, 16)) end)
	end
	if pwd:sub(1, 1) ~= "/" then return end
	pwd = pwd:gsub("/+$", "")
	if pwd == "" then return "/" end
	if pwd == home then return "~" end
	if home and pwd:sub(1, #home + 1) == home .. "/" then return "~" .. pwd:sub(#home + 1) end
	return pwd
end

local function focused_block(view)
	for _, window in ipairs(view.windows or {}) do
		if window.window_id == view.active_window_id then return window.focused_block_id end
	end
end

local function base_label(label)
	local base, suffix = label:match("^(.-)(%b())$")
	if base and base ~= "" then
		local path = suffix:sub(2, -2)
		if path == "~" or path:sub(1, 2) == "~/" or path:sub(1, 1) == "/" then return base end
	end
	return label
end

-- Seed each terminal so the first cd after a restart can be recognized.
local function remember_session(session)
	local id = session.session_id
	local view = rex.session.view({ session_id = id })
	if not view then return end
	local state = session_state(id)
	for _, window in ipairs(view.windows or {}) do
		for _, layer in ipairs(window.layers or {}) do
			for _, block in ipairs(layer.blocks or {}) do
				if block.creator_name == "com.superlogical.terminal" then
					local info = rex.block.call(block.creator_name, "pwd", { session_id = id, block_id = block.block_id })
					state.paths[block.block_id] = info and directory(info.pwd)
				end
			end
		end
	end

	-- Accept a legacy basename suffix only when the focused terminal confirms it.
	local label, path = view.label, state.paths[focused_block(view)]
	if not path or label:sub(-1) ~= ")" then return end
	for _, candidate in ipairs({ path, path:match("[^/]+$") }) do
		local suffix = "(" .. candidate .. ")"
		if #label > #suffix and label:sub(-#suffix) == suffix then
			state.label, state.base = label, label:sub(1, -#suffix - 1)
			return
		end
	end
end

local snapshot = assert(rex.call("session.attach_all", { event_scope = "all" }))
for _, session in ipairs(snapshot.sessions or {}) do remember_session(session) end

rex.on("terminal.pwd_changed", function(ctx, event)
	local path = directory(event.pwd)
	if not path then return end
	local id, block = ctx.session_id, ctx.block_id
	local state = session_state(id)
	local previous = state.paths[block]
	if previous == path then return end
	if previous then
		local view = assert(rex.session.view({ session_id = id }))
		if focused_block(view) == block then
			local base = state.label == view.label and state.base or base_label(view.label)
			local label = base .. "(" .. path .. ")"
			if label ~= view.label then assert(rex.session.set_label({ session_id = id, label = label })) end
			state.label, state.base = label, base
		end
	end
	state.paths[block] = path
end)

rex.on("session_destroyed", function(_, event) known[event.payload.session_id] = nil end)
