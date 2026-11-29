local M = {}

local SHELL_PROGRAMS = {
	sh = true, bash = true, zsh = true, fish = true, dash = true,
	ksh = true, tcsh = true, csh = true, nu = true,
}

local PROGRAM_ICONS = {}
for icon, names in pairs({
	code = { "vim", "nvim", "vi", "hx", "helix", "nano", "emacs", "kak", "micro", "claude", "codex", "opencode", "gemini", "aider", "goose", "pi", "cursor" },
	branch = { "git", "lazygit", "tig", "gh", "jj", "delta", "wt" },
	database = { "psql", "mysql", "sqlite3", "mongosh", "redis-cli", "pgcli", "mycli", "duckdb", "usql" },
	document = { "leaf", "less", "man", "bat", "glow", "mdcat" },
	server = { "ssh", "mosh", "docker", "podman", "kubectl", "k9s", "lazydocker", "nginx", "caddy", "orb" },
	package = { "cargo", "npm", "pnpm", "yarn", "bun", "deno", "go", "python", "python3", "uv", "pip", "node", "ruby", "make", "cmake", "just", "mise", "brew" },
	globe = { "curl", "http", "xh", "w3m", "lynx" },
}) do
	for _, name in ipairs(names) do
		PROGRAM_ICONS[name] = icon
	end
end

local function shorten_path(path)
	if not path then
		return nil
	end
	local home = os.getenv("HOME")
	if home and home ~= "" then
		home = home:gsub("/+$", "")
		if path == home then
			return "~"
		end
		if path:sub(1, #home + 1) == home .. "/" then
			return "~" .. path:sub(#home + 1)
		end
	end
	return path
end

local function normalize_cwd(cwd)
	if type(cwd) ~= "string" or cwd == "" then
		return nil
	end
	if cwd ~= "/" then
		local trimmed = cwd:gsub("/+$", "")
		cwd = trimmed ~= "" and trimmed or "/"
	end
	return cwd
end

local function extract_programs(processes)
	local apps, shells, seen = {}, {}, {}
	for _, process in ipairs(processes) do
		local name = process and process.foreground and process.foreground.name
		if type(name) == "string" and name ~= "" then
			name = (name:match("[^/]+$") or name):gsub("^%-", "")
			local key = name:lower()
			if name ~= "" and not seen[key] then
				seen[key] = true
				table.insert(SHELL_PROGRAMS[key] and shells or apps, name)
			end
		end
	end
	return #apps > 0 and apps or shells
end

local function view_blocks(view)
	local blocks, seen = {}, {}
	for _, window in ipairs(view and view.windows or {}) do
		for _, layer in ipairs(window.layers or {}) do
			for _, block in ipairs(layer.blocks or {}) do
				if block.block_id and not seen[block.block_id] then
					seen[block.block_id] = true
					table.insert(blocks, block)
				end
			end
		end
	end
	return blocks
end

local function view_block_set(view)
	local seen = {}
	for _, window in ipairs(view and view.windows or {}) do
		for _, layer in ipairs(window.layers or {}) do
			for _, block in ipairs(layer.blocks or {}) do
				if block.block_id then
					seen[block.block_id] = true
				end
			end
		end
	end
	return seen
end

-- Keep each Git command's binary output on its own pipe. Paths are positional
-- arguments, including when they contain quotes, shell syntax or newlines.
local GIT_BATCH = [=[
args=()
while [[ $1 != -- ]]; do args+=("$1"); shift; done
shift
query() {
    [[ -n $1 ]] || return 0
    git -C "$1" "${args[@]}" 2>/dev/null
    printf '\0exit %d\0' "$?"
}
cat <(query "$1") <(query "$2") <(query "$3") <(query "$4") <(query "$5") <(query "$6")
]=]

local function git_outputs(paths, args)
	local outputs = {}
	if #paths == 0 then return outputs end
	if #paths == 1 then
		local argv = { "git", "-C", paths[1] }
		for _, arg in ipairs(args) do table.insert(argv, arg) end
		local result = assert(rex.exec(argv))
		if result.ok then outputs[paths[1]] = result.stdout end
		return outputs
	end
	for first = 1, #paths, 6 do
		local last = math.min(first + 5, #paths)
		local argv = { "bash", "-c", GIT_BATCH, "git-batch" }
		for _, arg in ipairs(args) do table.insert(argv, arg) end
		table.insert(argv, "--")
		for i = first, last do table.insert(argv, paths[i]) end
		local result = assert(rex.exec(argv))
		assert(result.ok, result.stderr)
		local offset = 1
		for i = first, last do
			-- Neither a rev-parse path nor a worktree porcelain field can contain this record.
			local start, finish, code = result.stdout:find("%zexit (%d+)%z", offset)
			assert(start, "Incomplete Git batch result")
			if code == "0" then outputs[paths[i]] = result.stdout:sub(offset, start - 1) end
			offset = finish + 1
		end
	end
	return outputs
end

local function session_icon(programs)
	for _, name in ipairs(programs) do
		local icon = PROGRAM_ICONS[name:lower()]
		if icon then
			return icon
		end
	end
	return "terminal"
end

function M.setup(common)
	assert(common, "session_common is required")

	local terminal_creator = common.TERMINAL
	local terminal_process = common.terminal_process
	local prompt_answer = common.prompt_answer

	local function fetch_session_view(session_id)
		local view, err = rex.call("session.view", { session_id = session_id })
		if type(view) == "table" then
			return view
		end
		if type(err) == "string" and err:find("session_not_found", 1, true) then
			return nil
		end
		local attached = rex.call("session.attach", { session_id = session_id })
		if type(attached) == "table" and type(attached.view) == "table" then
			return attached.view
		end
		return nil
	end

	-- A linked worktree shares its Git common directory with the primary checkout.
	local function discover_trees(cwds)
		local checkout_by_cwd, representatives, seen_repos = {}, {}, {}
		local directories = git_outputs(cwds, { "rev-parse", "--show-toplevel", "--path-format=absolute", "--git-common-dir" })
		for cwd, output in pairs(directories) do
			local checkout, repo = output:match("^([^\n]+)\n([^\n]+)\n$")
			if not checkout then
				-- rev-parse has no NUL-delimited mode. Resolve a path containing a newline on its own.
				checkout = common.git_root(cwd)
				repo = checkout
			end
			checkout_by_cwd[cwd] = checkout
			if repo and not seen_repos[repo] then
				seen_repos[repo] = true
				table.insert(representatives, checkout)
			end
		end

		local by_checkout = {}
		for _, output in pairs(git_outputs(representatives, { "worktree", "list", "--porcelain", "-z" })) do
			-- Git lists the primary checkout first, including when queried from a linked worktree.
			local project = assert(output:match("^worktree ([^%z]+)"))
			for entry in output:gmatch("(.-)%z%z") do
				if not entry:match("%zbare$") and not entry:match("%zprunable") then
					local path = assert(entry:match("^worktree ([^%z]+)"))
					local branch = entry:match("%zbranch refs/heads/([^%z]+)")
					local head = entry:match("%zHEAD (%x+)") or ""
					by_checkout[path] = { path = path, title = branch or ("HEAD " .. head:sub(1, 8)), project = project }
				end
			end
		end
		local trees = {}
		for cwd, checkout in pairs(checkout_by_cwd) do trees[cwd] = by_checkout[checkout] end
		return trees
	end

	local function project_session_groups(current, current_block)
		local groups, groups_by_key = {}, {}
		local panes, cwds, seen_cwds = {}, {}, {}
		local other = {
			key = "__other__",
			path = nil,
			title = "Other sessions",
			is_other = true,
			is_current = false,
			is_focused = false,
			sessions = {},
			entries_by_session = {},
		}
		local function get_dir_group(path)
			local group = groups_by_key[path]
			if not group then
				group = {
					key = path,
					path = path,
					title = shorten_path(path),
					is_other = false,
					is_current = false,
					is_focused = false,
					sessions = {},
					entries_by_session = {},
				}
				groups_by_key[path] = group
				table.insert(groups, group)
			end
			return group
		end

		local function add_session_to_group(group, session, programs, tree, block_id, is_focused_block)
			local entry = group.entries_by_session[session.session_id]
			if not entry then
				entry = {
					session = session,
					programs = programs,
					trees = {},
					trees_by_path = {},
					blocks = {},
					blocks_by_id = {},
				}
				group.entries_by_session[session.session_id] = entry
				table.insert(group.sessions, entry)
			end
			if tree and not entry.trees_by_path[tree.path] then
				entry.trees_by_path[tree.path] = true
				table.insert(entry.trees, { branch = tree.title, dir = tree.path })
			end
			if block_id and not entry.blocks_by_id[block_id] then
				entry.blocks_by_id[block_id] = true
				table.insert(entry.blocks, block_id)
			end
			if session.session_id == current then
				group.is_current = true
				if is_focused_block then
					group.is_focused = true
				end
			end
		end

		local sessions = assert(rex.call("session.list")).sessions or {}
		for _, session in ipairs(sessions) do
			local view = fetch_session_view(session.session_id)
			if view then
				local processes, pane_dirs = {}, {}
				for _, block in ipairs(view_blocks(view)) do
					if block.creator_name == nil or block.creator_name == terminal_creator then
						local process = terminal_process(session.session_id, block.block_id)
						if type(process) == "table" then
							table.insert(processes, process)
							local cwd = normalize_cwd(type(process.foreground) == "table" and process.foreground.cwd)
							if cwd then
								table.insert(pane_dirs, {
									block_id = block.block_id,
									cwd = cwd,
									is_focused = (session.session_id == current and block.block_id == current_block),
								})
							end
						end
					end
				end

				local programs = extract_programs(processes)
				if #pane_dirs == 0 then
					add_session_to_group(other, session, programs, nil, nil, false)
				else
					for _, pane in ipairs(pane_dirs) do
						pane.session, pane.programs = session, programs
						table.insert(panes, pane)
						if not seen_cwds[pane.cwd] then
							seen_cwds[pane.cwd] = true
							table.insert(cwds, pane.cwd)
						end
					end
				end
			end
		end

		local trees = discover_trees(cwds)
		for _, pane in ipairs(panes) do
			local tree = trees[pane.cwd]
			local group = get_dir_group(tree and tree.project or pane.cwd)
			add_session_to_group(group, pane.session, pane.programs, tree, pane.block_id, pane.is_focused)
		end

		if #other.sessions > 0 then
			table.insert(groups, other)
		end

		table.sort(groups, function(a, b)
			if a.is_focused ~= b.is_focused then
				return a.is_focused
			end
			if a.is_current ~= b.is_current then
				return a.is_current
			end
			if a.is_other ~= b.is_other then
				return not a.is_other
			end
			return (a.path or "") < (b.path or "")
		end)

		for _, group in ipairs(groups) do
			table.sort(group.sessions, function(a, b)
				local a_curr = a.session.session_id == current
				local b_curr = b.session.session_id == current
				if a_curr ~= b_curr then
					return a_curr
				end
				local a_label = (a.session.label or ""):lower()
				local b_label = (b.session.label or ""):lower()
				if a_label ~= b_label then
					return a_label < b_label
				end
				return (a.session.session_id or "") < (b.session.session_id or "")
			end)
		end

		return groups
	end

	local function project_group_items(groups)
		local items, groups_by_id = {}, {}
		for _, group in ipairs(groups) do
			local item_id = "group:" .. group.key
			groups_by_id[item_id] = group
			local detail
			if #group.sessions == 1 then
				detail = group.is_current and "Current" or nil
			else
				detail = group.is_current and ("Current · " .. #group.sessions) or (#group.sessions .. " sessions")
			end
			table.insert(items, {
				id = item_id,
				title = group.title,
				icon = "folder",
				detail = detail,
			})
		end
		return items, groups_by_id
	end

	local function group_session_items(group, current)
		local items, entries_by_id = {}, {}
		for _, entry in ipairs(group.sessions) do
			local session = entry.session
			local item_id = "session:" .. session.session_id
			entries_by_id[item_id] = entry
			local programs = entry.programs or {}
			local parts = {}
			for _, tree in ipairs(entry.trees or {}) do
				if tree.dir and tree.dir ~= group.path then
					table.insert(parts, tree.branch .. " · " .. shorten_path(tree.dir))
				else
					table.insert(parts, tree.branch)
				end
			end
			if #programs > 0 then
				table.insert(parts, table.concat(programs, " · "))
			end
			table.insert(items, {
				id = item_id,
				title = session.label or session.session_id,
				subtitle = #parts > 0 and table.concat(parts, " · ") or nil,
				icon = session_icon(programs),
				detail = session.session_id == current and "Current" or nil,
			})
		end
		table.insert(items, {
			id = "__back__",
			title = "← Back to projects",
		})
		return items, entries_by_id
	end

	local function live_group_sessions(group)
		local live = {}
		for _, entry in ipairs(group.sessions) do
			local view = fetch_session_view(entry.session.session_id)
			if view then
				local entry_blocks = entry.blocks or {}
				if #entry_blocks == 0 then
					table.insert(live, entry)
				else
					local present = view_block_set(view)
					local filtered, filtered_by_id = {}, {}
					for _, block_id in ipairs(entry_blocks) do
						if present[block_id] then
							filtered_by_id[block_id] = true
							table.insert(filtered, block_id)
						end
					end
					if #filtered > 0 then
						entry.blocks = filtered
						entry.blocks_by_id = filtered_by_id
						table.insert(live, entry)
					end
				end
			end
		end
		return live
	end

	local function pick_target_block(entry, view)
		local blocks = entry.blocks or {}
		if #blocks == 0 then
			return nil, false
		end
		local present = view_block_set(view)
		local live_matching, live_matching_by_id = {}, {}
		for _, block_id in ipairs(blocks) do
			if present[block_id] then
				live_matching_by_id[block_id] = true
				table.insert(live_matching, block_id)
			end
		end
		if #live_matching == 0 then
			return nil, false
		end
		if type(view) == "table" and type(view.windows) == "table" then
			local fallback_window_block
			for _, window in ipairs(view.windows) do
				local focused = window.focused_block_id
				if focused and live_matching_by_id[focused] then
					if window.window_id == view.active_window_id then
						return focused, true
					elseif not fallback_window_block then
						fallback_window_block = focused
					end
				end
			end
			if fallback_window_block then
				return fallback_window_block, true
			end
		end
		return live_matching[1], true
	end

	local function select_entry(entry)
		local view = fetch_session_view(entry.session.session_id)
		if not view then
			return false
		end
		if #(entry.blocks or {}) > 0 then
			local block_id, ok = pick_target_block(entry, view)
			if not ok or not block_id then
				return false
			end
			local focused = rex.call("session.focus_block", {
				session_id = entry.session.session_id,
				block_id = block_id,
			})
			if not focused then
				return false
			end
		end
		rex.client.queue("session.select", { session_id = entry.session.session_id })
		return true
	end

	rex.action({
		name = "project_sessions",
		title = "Project sessions",
		run = function(ctx)
			assert(ctx.client_id, "Open the picker from a Rex app client")
			while true do
				local groups = project_session_groups(ctx.session_id, ctx.block_id)
				if #groups == 0 then
					return
				end
				local group_items, groups_by_id = project_group_items(groups)
				local choice = prompt_answer(rex.ui.pick({
					title = "Projects",
					placeholder = "Filter projects",
					items = group_items,
				}))
				if not choice then
					return
				end
				local group = groups_by_id[choice]
				if not group then
					return
				end
				if #group.sessions == 1 then
					if select_entry(group.sessions[1]) then
						return
					end
				else
					group.sessions = live_group_sessions(group)
					if #group.sessions == 1 then
						if select_entry(group.sessions[1]) then
							return
						end
					elseif #group.sessions > 1 then
						local session_items, entries_by_id = group_session_items(group, ctx.session_id)
						local session_choice = prompt_answer(rex.ui.pick({
							title = group.title,
							placeholder = "Filter sessions",
							items = session_items,
						}))
						if not session_choice then
							return
						end
						if session_choice ~= "__back__" then
							local entry = entries_by_id[session_choice]
							if entry and select_entry(entry) then
								return
							end
						end
					end
				end
			end
		end,
	})
end

return M
