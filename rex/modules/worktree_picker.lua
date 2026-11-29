local M = {}

function M.setup(common)
	assert(common, "session_common is required")

	local shell = common.SHELL
	local terminal_process = common.terminal_process
	local run_command = common.run_command
	local prompt_answer = common.prompt_answer
	local git_root = common.git_root
	local session_inventory = common.session_inventory
	local select_session = common.select_session

	local function list_worktrees(cwd)
		local git = assert(rex.exec({ "git", "rev-parse", "--git-dir" }, { cwd = cwd, env = { LC_ALL = "C" } }))
		if not git.ok and git.stderr:find("not a git repository", 1, true) then
			return {}, {}
		end

		local result = assert(rex.json.decode(run_command(cwd, { "wt", "list", "--format=json" })))
		local schema2 = result.schema == 2
		local rows = schema2 and assert(result.items, "Worktrunk did not return worktree rows") or result
		local items, removable, main_path = {}, {}, nil
		for _, row in ipairs(rows) do
			local tree = schema2 and (row.worktree or {}) or row
			if tree.path then
				local head = row.head or row.commit or {}
				local item = {
					id = tree.path,
					title = row.branch or ("Detached HEAD " .. (head.sha or ""):sub(1, 8)),
					subtitle = tree.path,
					icon = "branch",
					detail = (tree.current or tree.is_current) and "Current" or nil,
				}
				table.insert(items, item)
				if tree.main or tree.is_main then
					main_path = tree.path
				else
					table.insert(removable, item)
				end
			end
		end
		return items, removable, main_path
	end

	local function worktree_sessions(path)
		local matches = {}
		for _, session in ipairs(session_inventory()) do
			if session.root == path then
				table.insert(matches, session)
			end
		end
		return matches
	end

	local function open_worktree_session(path)
		path = assert(git_root(path, true), "Worktree is no longer available: " .. path)
		local session = worktree_sessions(path)[1]
		if not session then
			session = assert(rex.call("session.create", {
				label = path:match("[^/]+$"),
				initial_windows = {
					{ window_label = "Terminal", layout = rex.layout.block({ flavor = shell, options = { cwd = path } }) },
				},
			}))
		end
		select_session(session, path)
	end

	local function remove_worktree(ctx, cwd, item, main_path)
		local sessions = worktree_sessions(item.id)
		local confirmed = prompt_answer(rex.ui.pick({
			title = "Remove " .. item.title .. "?",
			items = {
				{ id = "cancel", title = "Cancel" },
				{
					id = "remove",
					title = "Remove worktree",
					subtitle = item.subtitle,
					detail = #sessions > 0 and ("Closes Rex sessions: " .. #sessions) or nil,
				},
			},
		}))
		if confirmed ~= "remove" then
			return
		end

		local output = run_command(cwd, { "wt", "remove", "--foreground", "--format=json", "--", item.id })
		local removed = assert(rex.json.decode(output))[1]
		assert(removed and removed.kind == "worktree" and removed.path == item.id, "Worktree removal was not confirmed")

		local close_current = false
		for _, session in ipairs(sessions) do
			if session.session_id == ctx.session_id then
				close_current = true
			else
				assert(rex.call("session.destroy", { session_id = session.session_id }))
			end
		end
		if close_current then
			if main_path then
				open_worktree_session(main_path)
			end
			assert(rex.call("session.destroy", { session_id = ctx.session_id }))
		end
	end

	rex.action({
		name = "worktree_picker",
		title = "Open Rex Worktree Picker",
		run = function(ctx)
			assert(ctx.client_id, "Open the picker from a Rex app client")
			assert(ctx.block_id, "Open the picker from a terminal pane")
			local process = assert(terminal_process(ctx.session_id, ctx.block_id))
			local cwd = assert(process.foreground and process.foreground.cwd, "Cannot determine the terminal directory")
			local items, removable, main_path = list_worktrees(cwd)
			if #items > 0 then
				table.insert(items, 1, { id = "create", title = "New worktree…", icon = "plus" })
			end
			if #removable > 0 then
				table.insert(items, 2, { id = "remove", title = "Remove worktree…" })
			end
			local choice = prompt_answer(rex.ui.pick({
				title = "Git worktrees",
				placeholder = "Filter worktrees",
				items = items,
			}))
			if not choice then
				return
			end
			if choice == "remove" then
				local path = prompt_answer(rex.ui.pick({ title = "Remove worktree", items = removable }))
				for _, item in ipairs(removable) do
					if item.id == path then
						return remove_worktree(ctx, cwd, item, main_path)
					end
				end
				return
			end

			local argv = { "wt", "switch", "--no-cd", "--format=json" }
			if choice == "create" then
				choice = prompt_answer(rex.ui.input({
					title = "New worktree branch",
					placeholder = "feature/…",
					confirm = "Create worktree",
				}))
				if not choice then
					return
				end
				choice = choice:match("^%s*(.-)%s*$")
				assert(choice ~= "" and choice:sub(1, 1) ~= "-", "Enter a valid branch name")
				run_command(cwd, { "git", "check-ref-format", "refs/heads/" .. choice })
				table.insert(argv, "--create")
			end
			table.insert(argv, choice)
			local result = assert(rex.json.decode(run_command(cwd, argv)))
			open_worktree_session(assert(result.path, "Worktrunk did not return a worktree path"))
		end,
	})
end

return M
