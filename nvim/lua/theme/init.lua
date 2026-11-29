local M = {}

local default_scheme = "minischeme"
local mini_schemes = { "randomhue", "minispring", "minisummer", "miniautumn", "miniwinter", "minischeme" }
local group = vim.api.nvim_create_augroup("sjvim_theme", { clear = true })

-- Screenkey applies these links in its own highlight namespace on first use.
M.screenkey_highlights = {
  ["screenkey.hl.key"] = { link = "Type" },
  ["screenkey.hl.map"] = { link = "Keyword" },
  ["screenkey.hl.sep"] = { link = "Normal" },
}

-- A command or picker preview can be the first use of mini.hues.
vim.api.nvim_create_autocmd("ColorSchemePre", {
  group = group,
  pattern = mini_schemes,
  callback = function()
    require("loader").packadd("mini.hues")
    vim.api.nvim_clear_autocmds({ group = group, event = "ColorSchemePre" })
  end,
})

local hl = vim.api.nvim_set_hl
vim.api.nvim_create_autocmd("ColorScheme", {
  group = group,
  pattern = mini_schemes,
  callback = function()
    local palette = require("mini.hues").get_palette()
    hl(0, "Comment", { fg = palette.fg_mid })
    hl(0, "Visual", { bg = palette.accent_bg })
    hl(0, "PmenuSel", { fg = palette.fg, bg = palette.accent_bg, reverse = false })
  end,
})

vim.api.nvim_create_autocmd("ColorScheme", {
  group = group,
  callback = function()
    hl(0, "CursorLineIndent", { link = "Visual", default = true })
    hl(0, "MultiCursorCursor", { reverse = true })
    hl(0, "MultiCursorVisual", { link = "Visual" })
    hl(0, "MultiCursorSign", { link = "SignColumn" })
    hl(0, "MultiCursorMatchPreview", { link = "IncSearch" })
    hl(0, "MultiCursorDisabledCursor", { reverse = true })
    hl(0, "MultiCursorDisabledVisual", { link = "Visual" })
    hl(0, "MultiCursorDisabledSign", { link = "SignColumn" })
  end,
})

--- Load a theme or colorscheme variant, falling back to mini.hues on failure.
---@param name? string Theme name, e.g. "minispring"
function M.load(name)
  name = name or default_scheme
  if name == "mini-hues" then
    name = "minischeme"
  end
  local ok, err = pcall(vim.cmd.colorscheme, name)
  if not ok then
    vim.notify(("Failed to load colorscheme %s:\n%s"):format(name, err), vim.log.levels.WARN)
    vim.cmd.colorscheme("minischeme")
  end
end

return M
