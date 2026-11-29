local M = {}

M.TERMINAL = "com.superlogical.terminal"
M.SHELL = M.TERMINAL .. ".shell"

local state_dir = (os.getenv("XDG_STATE_HOME") or (assert(os.getenv("HOME")) .. "/.local/state")) .. "/rex"
local roots_file = state_dir .. "/worktree-sessions.gitconfig"

function M.terminal_process(session_id, block_id)
	return rex.block.call(M.TERMINAL, "process", { session_id = session_id, block_id = block_id })
end

function M.run_command(cwd, argv)
	local opts = { cwd = cwd }
	if argv[1] == "wt" then
		-- Rex.app starts the server without Homebrew's bin directories on PATH.
		opts.env = { PATH = (os.getenv("PATH") or "/usr/bin:/bin") .. ":/opt/homebrew/bin:/usr/local/bin" }
	end
	local result = assert(rex.exec(argv, opts))
	if not result.ok then
		local message = result.stderr:match("^%s*(.-)%s*$")
		error(message ~= "" and message or argv[1] .. " exited with status " .. result.code, 0)
	end
	return result.stdout
end

function M.prompt_answer(answer, reason, detail)
	if answer == nil and reason ~= "cancelled" then
		error(detail or ("Rex prompt: " .. reason), 0)
	end
	return answer
end

local function saved_roots()
	local result = assert(rex.exec({ "git", "config", "--file", roots_file, "--null", "--get-regexp", "^session\\..*\\.worktree$" }))
	-- git config exits 1 when the file or matching keys do not exist yet.
	assert(result.ok or (result.code == 1 and result.stderr == ""), result.stderr)
	local roots = {}
	for id, path in result.stdout:gmatch("session%.([^\n]+)%.worktree\n([^%z]+)%z") do
		roots[id] = path
	end
	return roots
end

function M.git_root(cwd, require_root)
	local args = { "git", "-C", cwd, "rev-parse", "--show-toplevel" }
	if require_root then table.insert(args, "--show-prefix") end
	local result = assert(rex.exec(args))
	if not result.ok then return end
	-- An empty prefix verifies the directory is still the checkout root, including through a symlink.
	if require_root then return result.stdout:match("^(.*)\n\n$") end
	return (result.stdout:gsub("\n$", ""))
end

function M.session_inventory()
	local roots, by_cwd = saved_roots(), {}
	local sessions = assert(rex.call("session.list")).sessions or {}
	for _, session in ipairs(sessions) do
		session.root = roots[session.session_id]
		session.saved = session.root ~= nil
		if not session.saved then
			local attached = rex.call("session.attach", { session_id = session.session_id })
			local view = attached and attached.view
			for _, window in ipairs(view and view.windows or {}) do
				if window.window_id == view.active_window_id and window.focused_block_id then
					local process = M.terminal_process(session.session_id, window.focused_block_id)
					local cwd = process and process.foreground and process.foreground.cwd
					if cwd and cwd ~= "" then
						if cwd ~= "/" then
							local trimmed = cwd:gsub("/+$", "")
							cwd = trimmed ~= "" and trimmed or "/"
						end
						session.cwd = cwd
						if by_cwd[cwd] == nil then
							by_cwd[cwd] = M.git_root(cwd) or false
						end
						session.root = by_cwd[cwd] or nil
					end
					break
				end
			end
		end
	end
	return sessions
end

function M.select_session(session, path)
	if path and not session.saved then
		M.run_command(nil, { "mkdir", "-p", state_dir })
		M.run_command(nil, { "git", "config", "--file", roots_file, "session." .. session.session_id .. ".worktree", path })
	end
	rex.client.queue("session.select", { session_id = session.session_id })
end

return M
