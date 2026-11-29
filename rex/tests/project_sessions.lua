-- Run from the Rex config directory: rex do ./tests/project_sessions.lua
local function run(argv, opts)
	local result = assert(rex.exec(argv, opts))
	assert(result.ok, table.concat(argv, " ") .. "\n" .. result.stderr)
	return (result.stdout:gsub("\r?\n$", ""))
end

local temporary = run({ "mktemp", "-d" })
local function check()
	local root = run({ "pwd", "-P" }, { cwd = temporary })
	local project, sibling, empty = root .. "/picker-fixture", root .. "/sibling", root .. "/empty"
	local subdir = project .. "/sub"
	local notes = root .. "/notes"
	local detached_dir = root .. "/detached"
	run({ "mkdir", "-p", subdir, notes, detached_dir })

	local function git(...)
		run({ "git", "-c", "core.hooksPath=/dev/null", "-c", "commit.gpgSign=false", ... }, {
			env = { GIT_CONFIG_NOSYSTEM = "1", GIT_CONFIG_GLOBAL = "/dev/null" },
		})
	end
	git("init", "-q", "--template=", "-b", "base-branch", project)
	git("-C", project, "-c", "user.name=Rex Test", "-c", "user.email=rex@example.invalid", "commit", "-qm", "fixture", "--allow-empty")
	git("-C", project, "worktree", "add", "-qb", "sibling-branch", sibling)
	git("-C", project, "worktree", "add", "-qb", "empty-branch", empty)

	local labels = {
		alpha = "Alpha session",
		beta = "Beta session",
		sibling = "Sibling session",
		notes = "Notes session",
		unknown = "Unknown session",
	}
	local cwd = {
		alpha = project,
		alpha_shell = project,
		alpha_editor = subdir,
		alpha_agent = project,
		alpha_detached = detached_dir,
		alpha_placed_detached = detached_dir,
		beta = project,
		sibling = sibling,
		notes = notes,
	}
	local program_names = {
		alpha = "-zsh",
		alpha_shell = "-zsh",
		alpha_editor = "/opt/homebrew/bin/nvim",
		alpha_agent = "claude",
		alpha_detached = "vim",
		alpha_placed_detached = "vim",
		beta = "zsh",
		sibling = "lazygit",
		notes = "psql",
	}
	local function make_view(focused_block_id, block_ids, extra_blocks)
		local blocks = {}
		for _, id in ipairs(block_ids or {}) do
			if type(id) == "table" then
				blocks[#blocks + 1] = id
			else
				blocks[#blocks + 1] = { block_id = id, creator_name = "com.superlogical.terminal" }
			end
		end
		for _, blk in ipairs(extra_blocks or {}) do
			blocks[#blocks + 1] = blk
		end
		return {
			active_window_id = "tab",
			windows = {
				{
					window_id = "tab",
					focused_block_id = focused_block_id,
					layers = { { kind = "tiled", blocks = blocks } },
				},
			},
		}
	end

	local session_views = {
		alpha = make_view("alpha_shell", { "alpha_shell", "alpha_editor", "alpha_agent", "alpha_blank" }, {
			{ block_id = "alpha_browser", creator_name = "com.superlogical.browser" },
		}),
		beta = make_view("beta", { "beta" }),
		sibling = make_view("sibling", { "sibling" }),
		notes = make_view("notes", { "notes" }),
		unknown = make_view(nil, {}),
	}
	local attached = {}

	local function view_has_block(view, block_id)
		for _, window in ipairs(view and view.windows or {}) do
			for _, layer in ipairs(window.layers or {}) do
				for _, block in ipairs(layer.blocks or {}) do
					if block.block_id == block_id then
						return true
					end
				end
			end
		end
		return false
	end

	local bindings, action, chosen, focused_target
	local pick_specs, pick_queue = {}, {}
	local git_execs = 0
	local mock = { layout = rex.layout, json = rex.json }
	function mock.exec(...)
		git_execs = git_execs + 1
		return rex.exec(...)
	end
	function mock.action(def)
		if def.name == "project_sessions" then action = def.run end
	end
	function mock.bind(key, target) bindings[key] = target end
	function mock.call(name, args)
		if name == "session.list" then
			local sessions = {}
			for id, label in pairs(labels) do sessions[#sessions + 1] = { session_id = id, label = label } end
			return { sessions = sessions }
		elseif name == "session.view" then
			local view = session_views[args.session_id]
			if not view then
				return nil, "session_not_found"
			end
			if not attached[args.session_id] then
				return nil, "stream is not attached to session " .. args.session_id .. " (status=409 code=conflict)"
			end
			return view
		elseif name == "session.attach" then
			local view = session_views[args.session_id]
			if not view then
				return nil, "session_not_found"
			end
			attached[args.session_id] = true
			return { client_id = "test-client", view = view }
		elseif name == "session.focus_block" then
			assert(attached[args.session_id], "focus_block requires attached session")
			assert(not chosen, "focus_block must run before session.select")
			local view = session_views[args.session_id]
			if not view then
				return nil, "session_not_found"
			end
			if not view_has_block(view, args.block_id) then
				return nil, "not_found"
			end
			focused_target = { session_id = args.session_id, block_id = args.block_id }
			return { revision = 1 }
		end
		error("unexpected Rex call: " .. name)
	end
	mock.block = { call = function(_, method, args)
		assert(method == "process", "expected a terminal process lookup")
		local dir = cwd[args.block_id]
		if not dir then
			return {}
		end
		return { foreground = { cwd = dir, name = program_names[args.block_id] } }
	end }
	mock.client = { queue = function(name, args)
		assert(name == "session.select" and not chosen, "expected one session selection")
		chosen = assert(args.session_id)
	end }
	mock.ui = { pick = function(spec)
		table.insert(pick_specs, spec)
		local next_answer = table.remove(pick_queue, 1)
		if next_answer then
			if next_answer.on_pick then
				next_answer.on_pick()
			end
			return next_answer.choice, next_answer.reason, next_answer.detail
		end
		return nil, "cancelled"
	end }

	local function reload()
		bindings, action = {}, nil
		local env = setmetatable({ rex = mock }, { __index = _G })
		env.os = setmetatable({ getenv = function(name)
			if name == "XDG_STATE_HOME" then return root .. "/state" end
			if name == "HOME" then return root end
			return os.getenv(name)
		end }, { __index = os })
		env.dofile = function(path) return setfenv(assert(loadfile(path)), env)() end
		env.dofile("init.lua")
		assert(bindings["alt+s"] == "session.switch", "Alt+S must open the session switcher")
		assert(action and bindings["ctrl+a>o"] == "project_sessions", "Ctrl+A then O must open project_sessions")
		assert(bindings["alt+w"] == "worktree_picker", "Alt+W must keep its binding")
	end

	local function invoke(session_id, answers, block_id)
		chosen = nil
		focused_target = nil
		pick_specs = {}
		pick_queue = {}
		for _, answer in ipairs(answers or {}) do
			table.insert(pick_queue, type(answer) == "table" and answer or { choice = answer })
		end
		action({ client_id = "test-client", session_id = session_id, block_id = block_id or session_id, origin = "key" })
	end

	local function assert_item(item, expected)
		assert(item, "missing picker item: " .. tostring(expected.id))
		assert(item.id == expected.id, "expected id " .. tostring(expected.id) .. ", got " .. tostring(item.id))
		assert(item.title == expected.title, "expected title " .. tostring(expected.title) .. ", got " .. tostring(item.title))
		assert(item.subtitle == expected.subtitle, "expected subtitle " .. tostring(expected.subtitle) .. ", got " .. tostring(item.subtitle))
		assert(item.icon == expected.icon, "expected icon " .. tostring(expected.icon) .. ", got " .. tostring(item.icon))
		assert(item.detail == expected.detail, "expected detail " .. tostring(expected.detail) .. ", got " .. tostring(item.detail))
	end

	reload()

	-- 1. Page 1 layout when in alpha: directory groups only, no subtitle, current group first, empty worktree omitted.
	git_execs = 0
	invoke("alpha")
	assert(git_execs <= 2, "opening the picker made " .. git_execs .. " external calls for Git discovery")
	assert(#pick_specs == 1, "expected one picker invocation on cancel")
	assert(chosen == nil, "cancelling must not select a session")
	local page1 = pick_specs[1]
	assert(page1.title == "Projects", "unexpected page 1 title: " .. tostring(page1.title))
	assert(page1.placeholder == "Filter projects", "unexpected page 1 placeholder: " .. tostring(page1.placeholder))
	assert(#page1.items == 3, "expected 3 directory items, got " .. #page1.items)
	assert_item(page1.items[1], {
		id = "group:" .. project,
		title = "~/picker-fixture",
		icon = "folder",
		detail = "Current · 3",
	})
	assert_item(page1.items[2], {
		id = "group:" .. notes,
		title = "~/notes",
		icon = "folder",
	})
	assert_item(page1.items[3], {
		id = "group:__other__",
		title = "Other sessions",
		icon = "folder",
	})

	-- 2. Non-git current session moves its group to the top with detail = "Current".
	invoke("notes")
	assert(#pick_specs[1].items == 3)
	assert_item(pick_specs[1].items[1], {
		id = "group:" .. notes,
		title = "~/notes",
		icon = "folder",
		detail = "Current",
	})

	-- 3. Single-session directory enters directly without opening page 2, focusing its matching pane.
	invoke("alpha", { "group:" .. notes })
	assert(#pick_specs == 1, "single-session directory must not open page 2")
	assert(chosen == "notes", "expected direct session selection notes, got " .. tostring(chosen))
	assert(focused_target and focused_target.session_id == "notes" and focused_target.block_id == "notes", "expected focus on notes pane")

	-- 3b. "Other sessions" selects session without calling session.focus_block.
	invoke("alpha", { "group:__other__" })
	assert(#pick_specs == 1)
	assert(chosen == "unknown", "expected direct selection unknown, got " .. tostring(chosen))
	assert(focused_target == nil, "Other sessions must not call focus_block")

	-- 4. Multi-session directory opens page 2 with program-mapped icons and running programs in subtitle.
	invoke("alpha", { "group:" .. project, "session:beta" })
	assert(#pick_specs == 2, "multi-session directory must open page 2")
	local page2 = pick_specs[2]
	assert(page2.title == "~/picker-fixture", "unexpected page 2 title: " .. tostring(page2.title))
	assert(page2.placeholder == "Filter sessions", "unexpected page 2 placeholder: " .. tostring(page2.placeholder))
	assert(#page2.items == 4, "expected 4 page 2 items, got " .. #page2.items)
	assert_item(page2.items[1], {
		id = "session:alpha",
		title = "Alpha session",
		subtitle = "base-branch · nvim · claude",
		icon = "code",
		detail = "Current",
	})
	assert_item(page2.items[2], {
		id = "session:beta",
		title = "Beta session",
		subtitle = "base-branch · zsh",
		icon = "terminal",
	})
	assert_item(page2.items[3], {
		id = "session:sibling",
		title = "Sibling session",
		subtitle = "sibling-branch · ~/sibling · lazygit",
		icon = "branch",
	})
	assert_item(page2.items[4], {
		id = "__back__",
		title = "← Back to projects",
	})
	assert(chosen == "beta", "expected session selection beta, got " .. tostring(chosen))

	-- 5. Back navigation from page 2 returns to page 1.
	invoke("alpha", { "group:" .. project, "__back__", "group:" .. notes })
	assert(#pick_specs == 3, "backing out of page 2 must reopen page 1")
	assert(chosen == "notes", "expected session selection notes after back, got " .. tostring(chosen))

	-- 6. Cancelling on page 2 exits cleanly without selecting a session.
	invoke("alpha", { "group:" .. project, { reason = "cancelled" } })
	assert(#pick_specs == 2)
	assert(chosen == nil, "cancelling on page 2 must not select a session")

	-- 7. Multi-directory session appears in all matching groups, ordered by focused pane.
	cwd.alpha_agent = notes
	invoke("alpha", nil, "alpha_shell")
	assert(#pick_specs[1].items == 3)
	assert_item(pick_specs[1].items[1], {
		id = "group:" .. project,
		title = "~/picker-fixture",
		icon = "folder",
		detail = "Current · 3",
	})
	assert_item(pick_specs[1].items[2], {
		id = "group:" .. notes,
		title = "~/notes",
		icon = "folder",
		detail = "Current · 2",
	})
	assert_item(pick_specs[1].items[3], {
		id = "group:__other__",
		title = "Other sessions",
		icon = "folder",
	})

	invoke("alpha", { "group:" .. notes, "session:notes" }, "alpha_agent")
	assert(#pick_specs == 2)
	assert_item(pick_specs[1].items[1], {
		id = "group:" .. notes,
		title = "~/notes",
		icon = "folder",
		detail = "Current · 2",
	})
	assert_item(pick_specs[1].items[2], {
		id = "group:" .. project,
		title = "~/picker-fixture",
		icon = "folder",
		detail = "Current · 3",
	})
	assert_item(pick_specs[2].items[1], {
		id = "session:alpha",
		title = "Alpha session",
		subtitle = "nvim · claude",
		icon = "code",
		detail = "Current",
	})
	assert_item(pick_specs[2].items[2], {
		id = "session:notes",
		title = "Notes session",
		subtitle = "psql",
		icon = "database",
	})
	assert(chosen == "notes")

	invoke("alpha", { "group:" .. notes, "session:alpha" }, "alpha_shell")
	assert(chosen == "alpha")
	assert(focused_target and focused_target.session_id == "alpha" and focused_target.block_id == "alpha_agent", "expected focus on alpha_agent in ~/notes")

	session_views.alpha = {
		active_window_id = "tab1",
		windows = {
			{
				window_id = "tab1",
				focused_block_id = "alpha_agent",
				layers = { { kind = "tiled", blocks = { { block_id = "alpha_agent", creator_name = "com.superlogical.terminal" } } } },
			},
			{
				window_id = "tab2",
				focused_block_id = "alpha_editor",
				layers = {
					{
						kind = "tiled",
						blocks = {
							{ block_id = "alpha_shell", creator_name = "com.superlogical.terminal" },
							{ block_id = "alpha_editor", creator_name = "com.superlogical.terminal" },
						},
					},
				},
			},
		},
	}
	invoke("notes", { "group:" .. project, "session:alpha" }, "notes")
	assert(chosen == "alpha")
	assert(focused_target and focused_target.session_id == "alpha" and focused_target.block_id == "alpha_editor", "expected focus on background tab's focused matching pane alpha_editor")

	-- 8. Same session spanning two worktrees of one Git project deduplicates in group, combines worktrees in subtitle, and preserves active window's matching pane focus.
	cwd.beta_sibling = sibling
	program_names.beta_sibling = "zsh"
	session_views.beta = make_view("beta_sibling", { "beta", "beta_sibling" })
	invoke("alpha", { "group:" .. project, "session:beta" }, "alpha_shell")
	assert(#pick_specs[2].items == 4)
	assert_item(pick_specs[2].items[2], {
		id = "session:beta",
		title = "Beta session",
		subtitle = "base-branch · sibling-branch · ~/sibling · zsh",
		icon = "terminal",
	})
	assert(chosen == "beta")
	assert(focused_target and focused_target.session_id == "beta" and focused_target.block_id == "beta_sibling", "expected focus on beta_sibling")

	-- 9. Grouping tracks live pane cwd across selections and reloads without pinning.
	invoke("alpha", { "group:" .. project, "session:sibling" }, "alpha_shell")
	assert(chosen == "sibling")
	cwd.sibling = notes
	reload()
	attached = {}
	invoke("alpha", { "group:" .. notes, "session:sibling" }, "alpha_shell")
	assert(chosen == "sibling")
	assert_item(pick_specs[1].items[1], {
		id = "group:" .. project,
		title = "~/picker-fixture",
		icon = "folder",
		detail = "Current · 2",
	})
	assert_item(pick_specs[1].items[2], {
		id = "group:" .. notes,
		title = "~/notes",
		icon = "folder",
		detail = "Current · 3",
	})
	assert_item(pick_specs[2].items[3], {
		id = "session:sibling",
		title = "Sibling session",
		subtitle = "lazygit",
		icon = "branch",
	})

	-- 10. Deleted sessions (session_not_found) and closed panes absent from view are excluded immediately.
	labels.deleted = "Deleted session"
	local saved_alpha_view = session_views.alpha
	session_views.alpha = make_view("alpha_shell", { "alpha_shell", "alpha_editor" })
	invoke("alpha", nil, "alpha_shell")
	assert(#pick_specs[1].items == 3, "deleted session must not create extra group or enter Other sessions")
	assert_item(pick_specs[1].items[1], {
		id = "group:" .. project,
		title = "~/picker-fixture",
		icon = "folder",
		detail = "Current · 2",
	})
	assert_item(pick_specs[1].items[2], {
		id = "group:" .. notes,
		title = "~/notes",
		icon = "folder",
		detail = "2 sessions",
	})
	assert_item(pick_specs[1].items[3], {
		id = "group:__other__",
		title = "Other sessions",
		icon = "folder",
	})
	labels.deleted = nil
	session_views.alpha = saved_alpha_view

	-- 11. Back navigation refreshes Page 1, and closing a pane/session while picker is open does not jump to stale targets.
	local extra_dir = root .. "/extra"
	run({ "mkdir", "-p", extra_dir })
	labels.temp = "Temp session"
	cwd.temp_pane = extra_dir
	program_names.temp_pane = "fish"
	session_views.temp = make_view("temp_pane", { "temp_pane" })

	-- 11a. Deleting temp on Page 2 before clicking Back refreshes Page 1 without temp.
	invoke("alpha", {
		"group:" .. project,
		{
			choice = "__back__",
			on_pick = function()
				labels.temp = nil
				session_views.temp = nil
			end,
		},
	}, "alpha_shell")
	assert(#pick_specs == 3)
	assert(#pick_specs[1].items == 4, "extra group should appear before deletion")
	assert(#pick_specs[3].items == 3, "reopened Page 1 after Back must drop deleted session")

	-- 11b. Closing a single-session group's pane before Page 1 confirms refreshes Page 1 instead of jumping.
	labels.temp = "Temp session"
	session_views.temp = make_view("temp_pane", { "temp_pane" })
	invoke("alpha", {
		{
			choice = "group:" .. extra_dir,
			on_pick = function()
				session_views.temp = make_view(nil, {})
			end,
		},
	}, "alpha_shell")
	assert(#pick_specs == 2, "stale jump must refresh Page 1")
	assert(chosen == nil and focused_target == nil, "must not jump to a closed pane")
	assert(#pick_specs[2].items == 3, "refreshed Page 1 must omit the emptied group")

	-- 11c. Closing one of two matching panes in a session while Page 2 is open focuses the remaining live matching pane.
	session_views.alpha = saved_alpha_view
	invoke("notes", {
		"group:" .. project,
		{
			choice = "session:alpha",
			on_pick = function()
				session_views.alpha = make_view("alpha_shell", { "alpha_shell", "alpha_agent" })
			end,
		},
	}, "notes")
	assert(chosen == "alpha")
	assert(focused_target and focused_target.session_id == "alpha" and focused_target.block_id == "alpha_shell", "expected fallback to remaining live pane alpha_shell")
	labels.temp = nil
	session_views.temp = nil

	-- 12. Multiple batches preserve path boundaries, failed lookups and fresh branch labels.
	local unusual = root .. "/quote' $HOME\ncheckout"
	git("-C", project, "worktree", "add", "-qb", "unusual-branch", unusual)
	local function add_test_session(id, path)
		labels[id], cwd[id] = id, path
		session_views[id] = make_view(id, { id })
	end
	add_test_session("unusual", unusual)
	for i = 1, 7 do
		local path = root .. "/plain " .. i
		run({ "mkdir", "-p", path })
		add_test_session("plain" .. i, path)
	end
	add_test_session("missing", root .. "/does not exist")
	local function check_branch(branch)
		invoke("unusual", { "group:" .. project }, "unusual")
		local by_id = {}
		for _, item in ipairs(pick_specs[1].items) do by_id[item.id] = item end
		for i = 1, 7 do assert(by_id["group:" .. cwd["plain" .. i]]) end
		assert(by_id["group:" .. cwd.missing])
		assert_item(pick_specs[2].items[1], {
			id = "session:unusual", title = "unusual", icon = "terminal", detail = "Current",
			subtitle = branch .. " · ~/quote' $HOME\ncheckout",
		})
	end
	check_branch("unusual-branch")
	git("-C", unusual, "branch", "-m", "renamed-branch")
	check_branch("renamed-branch")

	-- 13. Non-cancel pick error propagates detail.
	local ok_err, err_msg = pcall(function()
		invoke("alpha", { { reason = "busy", detail = "Already prompting" } })
	end)
	assert(not ok_err and tostring(err_msg):find("Already prompting", 1, true), "expected picker error to propagate")
end

local ok, err = pcall(check)
run({ "rm", "-rf", "--", temporary })
assert(ok, err)
return "project_sessions regression passed"
