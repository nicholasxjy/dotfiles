-- Run from the Rex config directory: rex do ./tests/session_cwd_label.lua
local handlers, writes = {}, 0
local views = {}
local function session(id, label)
	views[id] = {
		label = label, active_window_id = "active",
		windows = {
			{ window_id = "other", focused_block_id = "elsewhere" },
			{ window_id = "active", focused_block_id = "shell" },
		},
	}
end
session("old", "build(rex)")
session("new", "notes (API)")
local reported = { old = "file://mac/Users/test/.config/rex" }
local mock = {
	on = function(event, fn) handlers[event] = fn end,
	call = function(method, args)
		assert(method == "session.attach_all" and args.event_scope == "all")
		local sessions = {}
		for id, view in pairs(views) do sessions[#sessions + 1] = { session_id = id, label = view.label } end
		return { sessions = sessions }
	end,
	session = {
		view = function(args) return views[args.session_id] end,
		set_label = function(args)
			writes = writes + 1
			views[args.session_id].label = args.label
			return {}
		end,
	},
	block = { call = function(creator, method, args)
		assert(creator == "com.superlogical.terminal" and method == "pwd" and args.block_id == "shell")
		return { pwd = reported[args.session_id] }
	end },
}
local function start()
	local env = setmetatable({ rex = mock, os = { getenv = function() return "/Users/test" end } }, { __index = _G })
	setfenv(assert(loadfile("session_cwd_label.lua")), env)()
end
local function change(id, pwd, expected, block)
	block = block or "shell"
	if block == "shell" then reported[id] = pwd end
	handlers["terminal.pwd_changed"]({ session_id = id, block_id = block }, { pwd = pwd })
	assert(views[id].label == expected, "expected " .. expected .. ", got " .. views[id].label)
end

start()
assert(writes == 0)
change("old", "file://mac/Users/test/src%20%28v2%29/%E4%B8%AD%E6%96%87", "build(~/src (v2)/中文)")
change("old", "/tmp", "build(~/src (v2)/中文)", "elsewhere")
change("old", "/tmp", "build(~/src (v2)/中文)", "unfocused-split")
change("old", "file:///Users/test/", "build(~)")
change("old", "file:///Users/test/", "build(~)")
change("old", "https://invalid/path", "build(~)")
change("old", nil, "build(~)")
assert(writes == 2)
change("new", "/Users/tester/100%20+done", "notes (API)(/Users/tester/100%20+done)")
change("old", "file:///", "build(/)")
views.old.label = "manual (review)"
change("old", "file:///tmp/a%28", "manual (review)(/tmp/a()")
start()
change("old", "/tmp/b", "manual (review)(/tmp/b)")
session("later", "fresh(~/previous)")
change("later", "/tmp", "fresh(/tmp)")
assert(views.new.label == "notes (API)(/Users/tester/100%20+done)")
handlers.session_destroyed({}, { payload = { session_id = "old" } })
return "session_cwd_label regression passed"
