-- Run with: nvim --headless -i NONE "+luafile tests/theme-switching.lua"
vim.defer_fn(function()
  local ok, err = xpcall(function()
    assert(vim.g.colors_name == "minischeme", "default theme failed to load")

    assert(not package.loaded["multicursor-nvim"], "theme loaded multicursor eagerly")
    vim.fn.maparg("\\", "n", false, true).callback()
    assert(package.loaded["multicursor-nvim"], "multicursor mapping failed to load the plugin")

    local function highlight(name)
      return vim.api.nvim_get_hl(0, { name = name })
    end

    vim.cmd("noautocmd colorscheme habamax")
    local builtin_comment = highlight("Comment")
    for _ = 1, 2 do
      for _, name in ipairs({
        "minispring",
        "minisummer",
        "miniautumn",
        "miniwinter",
        "randomhue",
        "minischeme",
        "habamax",
      }) do
        vim.cmd.colorscheme(name)
        assert(vim.g.colors_name == name, "failed to switch to " .. name)
        assert(highlight("CursorLineIndent").link == "Visual", "cursor indent link lost on " .. name)
        assert(highlight("MultiCursorMatchPreview").link == "IncSearch", "multicursor preview link lost on " .. name)
        if name == "habamax" then
          assert(vim.deep_equal(highlight("Comment"), builtin_comment), "mini.hues overrode habamax comments")
        else
          local palette = require("mini.hues").get_palette()
          assert(highlight("Comment").fg == tonumber(palette.fg_mid:sub(2), 16), "unexpected comment color on " .. name)
          assert(highlight("Visual").bg == tonumber(palette.accent_bg:sub(2), 16), "unexpected selection on " .. name)
          assert(highlight("PmenuSel").bg == highlight("Visual").bg, "unexpected menu selection on " .. name)
        end
      end
    end

    local theme = require("theme")
    theme.load("mini-hues")
    assert(vim.g.colors_name == "minischeme", "mini.hues alias failed")

    theme.load("habamax")
    local notify, warning = vim.notify, nil
    vim.notify = function(message, level)
      if level == vim.log.levels.WARN then
        warning = message
      end
    end
    theme.load("missing-test-colorscheme")
    vim.notify = notify
    assert(warning and warning:find("missing-test-colorscheme", 1, true), "missing fallback warning")
    assert(vim.g.colors_name == "minischeme", "missing theme did not fall back to minischeme")

    assert(vim.fn.maparg("<leader>fC", "n") ~= "", "theme picker keymap missing")
    require("fzf-lua.actions").colorscheme({ "miniwinter" }, {})
    assert(vim.g.colors_name == "miniwinter", "picker selection failed")
    local pre = vim.api.nvim_get_autocmds({ group = "sjvim_theme", event = "ColorSchemePre" })
    assert(#pre == 0, "theme setup is still registered")
    assert(vim.v.errmsg == "", vim.v.errmsg)
    print("PASS: theme switching, picker selection, fallback, palette and shared highlights")
  end, debug.traceback)
  if not ok then
    io.stderr:write(tostring(err) .. "\n")
    vim.cmd("cquit 1")
  else
    vim.cmd("qa!")
  end
end, 200)
