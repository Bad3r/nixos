-- Configure before nixvim runs `:colorscheme dark-2026`.
require("dark-2026").setup({
  on_highlights = function(hl, p)
    local nvim_tree = {
      NvimTreeNormal = { fg = p.fg_ui, bg = p.bg_panel },
      NvimTreeNormalNC = { fg = p.fg_ui, bg = p.bg_panel },
      NvimTreeWinSeparator = { fg = p.border, bg = p.bg_panel },
      NvimTreeEndOfBuffer = { fg = p.bg_panel, bg = p.bg_panel },
      NvimTreeRootFolder = { fg = p.fg_ui, bold = true },
      NvimTreeFolderName = { fg = p.fg_ui },
      NvimTreeOpenedFolderName = { fg = p.fg_ui, bold = true },
      NvimTreeEmptyFolderName = { fg = p.fg_dim },
      NvimTreeFolderIcon = { fg = p.fg_dim },
      NvimTreeIndentMarker = { fg = p.fg_gutter },
      NvimTreeCursorLine = { bg = p.bg_sel_list },
      NvimTreeSymlink = { fg = p.link },
      NvimTreeSpecialFile = { fg = p.type },
      NvimTreeGitNew = { fg = p.git_add },
      NvimTreeGitDirty = { fg = p.git_change },
      NvimTreeGitDeleted = { fg = p.git_delete },
      NvimTreeGitStaged = { fg = p.git_add },
      NvimTreeGitMerge = { fg = p.error },
      NvimTreeGitRenamed = { fg = p.git_change },
      NvimTreeGitIgnored = { fg = p.git_ignored },
    }
    for group, spec in pairs(nvim_tree) do
      hl[group] = spec
    end
  end,
})

package.preload["nixvim.cmdline_history_source"] = function()
  local source = {}

  function source.new(opts)
    local self = setmetatable({}, { __index = source })
    self.opts = opts or {}
    self.limit = self.opts.limit or 200
    return self
  end

  function source:enabled()
    return vim.fn.getcmdtype() == ":"
  end

  local function starts_with(value, prefix)
    return value:sub(1, #prefix) == prefix
  end

  function source:get_completions(ctx, callback)
    local line = ctx.line or (ctx.get_line and ctx.get_line()) or vim.fn.getcmdline()
    local latest = vim.fn.histnr(":")
    local floor = math.max(1, latest - self.limit + 1)
    local seen = {}
    local items = {}
    local line_pos = ctx.cursor and (ctx.cursor[1] - 1) or 0

    for index = latest, floor, -1 do
      local command = vim.fn.histget(":", index)
      if
        command ~= nil
        and command ~= ""
        and command ~= line
        and starts_with(command, line)
        and not seen[command]
      then
        seen[command] = true
        items[#items + 1] = {
          label = command,
          filterText = command,
          sortText = string.format("%06d", latest - index),
          textEdit = {
            newText = command,
            range = {
              start = { line = line_pos, character = 0 },
              ["end"] = { line = line_pos, character = #line },
            },
          },
          insertTextFormat = vim.lsp.protocol.InsertTextFormat.PlainText,
          kind = require("blink.cmp.types").CompletionItemKind.Text,
        }
      end
    end

    callback({
      items = items,
      is_incomplete_backward = true,
      is_incomplete_forward = true,
    })
  end

  return source
end
