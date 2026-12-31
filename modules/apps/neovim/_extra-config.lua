-- luacheck: globals vim, read_globals OtterConfig
-- Scratch buffer auto-naming: assign timestamped names to unnamed buffers
-- so swap files become identifiable and recoverable after crashes.
-- On first save, the filename is enriched with a slug from the buffer content.
local scratch_augroup = vim.api.nvim_create_augroup("nvim_scratch_naming", { clear = true })
local swap_dir = vim.fn.stdpath("cache") .. "/swap"
vim.fn.mkdir(swap_dir, "p")

-- `//` suffix tells Vim to encode the full file path into the
-- swap filename, so files sharing a basename never collide.
vim.opt.directory = swap_dir .. "//"

local function assign_scratch_name(buf)
  if vim.api.nvim_buf_get_name(buf) ~= "" then
    return
  end
  if vim.bo[buf].buftype ~= "" then
    return
  end
  if not vim.bo[buf].modifiable then
    return
  end
  if not vim.bo[buf].buflisted then
    return
  end
  if vim.b[buf].scratch_named then
    return
  end

  local stamp = os.date("%Y-%m-%d-%H%M%S")
  local rand = string.format("%04x", vim.uv.hrtime() % 0x10000)
  local path = string.format("scratch-%s-%s.md", stamp, rand)
  vim.api.nvim_buf_set_name(buf, path)
  vim.b[buf].scratch_named = true
end

vim.api.nvim_create_autocmd("BufEnter", {
  group = scratch_augroup,
  callback = function(args)
    vim.schedule(function()
      if vim.api.nvim_buf_is_valid(args.buf) then
        assign_scratch_name(args.buf)
      end
    end)
  end,
})

vim.api.nvim_create_autocmd("BufWritePost", {
  group = scratch_augroup,
  callback = function(args)
    if not vim.b[args.buf].scratch_named then
      return
    end
    if vim.b[args.buf].scratch_slugified then
      return
    end

    local name = vim.api.nvim_buf_get_name(args.buf)
    -- `:w copy.txt` leaves the scratch file as it is.
    if args.match ~= name then
      return
    end
    local basename = vim.fn.fnamemodify(name, ":t")
    if not basename:match("^scratch%-%d%d%d%d%-%d%d%-%d%d%-%d%d%d%d%d%d%-%x%x%x%x%.md$") then
      return
    end

    local lines = vim.api.nvim_buf_get_lines(args.buf, 0, 20, false)
    local first = ""
    for _, line in ipairs(lines) do
      if line:match("%S") then
        first = line
        break
      end
    end
    if first == "" then
      return
    end

    local slug = first:lower():gsub("[^%w]+", "-"):gsub("^-+", ""):gsub("-+$", ""):sub(1, 40):gsub("-+$", "")
    if slug == "" then
      return
    end

    local old_path = name
    local new_path = name:gsub("%.md$", "-" .. slug .. ".md")
    if new_path == old_path then
      return
    end

    local ok = vim.uv.fs_rename(old_path, new_path)
    if not ok then
      return
    end
    vim.api.nvim_buf_set_name(args.buf, new_path)
    vim.b[args.buf].scratch_slugified = true
    -- Vim refuses a plain :w to a file the buffer has not written under its new name.
    vim.api.nvim_buf_call(args.buf, function()
      vim.cmd("silent write!")
    end)
  end,
})

-- Window-local Arabic viewing helpers for mixed RTL/LTR content.
local arabic_options = {
  wrap = true,
  linebreak = true,
  breakindent = true,
  rightleftcmd = "search",
  sidescrolloff = 0,
}

-- vim.wo[0][0] sets only the local value, as :setlocal does. It belongs to one
-- buffer in this window, and so does the state.
local function set_arabic_view(enabled)
  local key = "arabic_view_state_" .. vim.api.nvim_get_current_buf()
  local state = vim.w[key]

  if enabled then
    -- A split has the options of its first window already, so it saves nothing.
    if not state and not vim.wo.rightleft then
      state = {}
      for name in pairs(arabic_options) do
        state[name] = vim.wo[name]
      end
      vim.w[key] = state
    end
    for name, value in pairs(arabic_options) do
      vim.wo[0][0][name] = value
    end
    vim.go.arabicshape = true
  elseif state then
    for name, value in pairs(state) do
      vim.wo[0][0][name] = value
    end
    vim.w[key] = nil
  elseif vim.wo.rightleft then
    for name in pairs(arabic_options) do
      vim.cmd("setlocal " .. name .. "<")
    end
  end

  vim.wo[0][0].rightleft = enabled
end

vim.api.nvim_create_user_command("ArabicView", function(opts)
  local arg = opts.args ~= "" and opts.args or "toggle"

  if arg == "split" then
    vim.cmd("vsplit")
    set_arabic_view(true)
    return
  end

  if arg == "on" then
    set_arabic_view(true)
  elseif arg == "off" then
    set_arabic_view(false)
  elseif arg == "toggle" then
    set_arabic_view(not vim.wo.rightleft)
  else
    vim.notify("ArabicView expects on, off, toggle, or split", vim.log.levels.ERROR)
  end
end, {
  nargs = "?",
  complete = function()
    return { "on", "off", "toggle", "split" }
  end,
  desc = "Toggle Arabic-friendly window view",
})

vim.keymap.set("n", "<leader>ua", "<cmd>ArabicView toggle<CR>", {
  desc = "Toggle Arabic view",
  silent = true,
})
vim.keymap.set("n", "<leader>uA", "<cmd>ArabicView split<CR>", {
  desc = "Arabic view split",
  silent = true,
})

-- Filter otter diagnostics for nix files only
-- Intercepts vim.diagnostic.set() which is how otter forwards diagnostics
local orig_diagnostic_set = vim.diagnostic.set
vim.diagnostic.set = function(namespace, bufnr, diagnostics, opts)
  local ns_info = vim.diagnostic.get_namespace(namespace)
  local ns_name = ns_info and ns_info.name or ""
  local buf_name = vim.api.nvim_buf_get_name(bufnr)

  if ns_name:match("^otter%-lang%-") and buf_name:match("%.nix$") then
    return
  end

  return orig_diagnostic_set(namespace, bufnr, diagnostics, opts)
end

local function otter_has_injected_languages(bufnr)
  local main_lang = vim.bo[bufnr].filetype
  local parser_lang = vim.treesitter.language.get_lang(main_lang)
  if parser_lang == nil then
    return false
  end

  local ok_parser, parser = pcall(vim.treesitter.get_parser, bufnr, parser_lang)
  if not ok_parser or parser == nil then
    return false
  end

  local ok_parse = pcall(parser.parse, parser, true)
  if not ok_parse then
    return false
  end

  local injectable = rawget(_G, "OtterConfig") and OtterConfig.injectable_languages or {}
  local seen = {}
  for _, lang in ipairs(injectable) do
    seen[lang] = true
  end

  local function has_injected_tree(lang_tree)
    for lang, child_tree in pairs(lang_tree:children()) do
      if lang ~= main_lang and seen[lang] then
        return true
      end
      if has_injected_tree(child_tree) then
        return true
      end
    end
    return false
  end

  return has_injected_tree(parser)
end

-- Deferred otter activation to prevent blocking UI on file open.
-- Use the target buffer explicitly so delayed activation does not race into
-- whichever buffer happens to be current 150ms later.
vim.api.nvim_create_autocmd("FileType", {
  pattern = { "nix", "markdown", "quarto", "rmd" },
  callback = function(args)
    vim.defer_fn(function()
      if not vim.api.nvim_buf_is_valid(args.buf) or not vim.api.nvim_buf_is_loaded(args.buf) then
        return
      end
      if not otter_has_injected_languages(args.buf) then
        return
      end
      local ok, otter = pcall(require, "otter")
      if ok then
        vim.api.nvim_buf_call(args.buf, function()
          if vim.bo[args.buf].buftype ~= "" then
            return
          end
          otter.activate()
        end)
      end
    end, 150)
  end,
})

-- diffview: diagonal slashes for diff filler lines (lower visual noise than '-')
vim.opt.fillchars:append({ diff = "╱" })

-- :DvStash → quick stash inspector (per USAGE.md recipe)
vim.api.nvim_create_user_command("DvStash", function()
  vim.cmd("DiffviewFileHistory -g --range=stash")
end, { desc = "Inspect git stash via diffview" })

-- JSONL has no dedicated grammar, so reuse JSON's. The whole
-- file is not a single JSON document, but treesitter's error
-- recovery still highlights each object correctly across the
-- newline separators.
vim.treesitter.language.register("json", "jsonl")

-- Match Helix's `hx <dir>` / `:open <dir>` UX: replace any directory
-- buffer with Telescope's file finder rooted at that directory, and cd
-- into it when it was the sole startup argument.
local dir_fuzzy_group = vim.api.nvim_create_augroup("nvim_dir_fuzzy_open", { clear = true })
local function open_dir_picker(buf, should_cd)
  local dir = vim.api.nvim_buf_get_name(buf)
  if vim.b[buf].dir_fuzzy_opened or vim.fn.isdirectory(dir) ~= 1 then
    return
  end
  vim.b[buf].dir_fuzzy_opened = true

  dir = vim.fn.fnamemodify(dir, ":p")
  if should_cd then
    vim.api.nvim_set_current_dir(dir)
  end
  vim.bo[buf].buflisted = false
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].swapfile = false
  vim.bo[buf].modifiable = false

  vim.api.nvim_create_autocmd("BufUnload", {
    group = dir_fuzzy_group,
    buffer = buf,
    once = true,
    callback = function()
      if vim.api.nvim_buf_is_valid(buf) then
        vim.b[buf].dir_fuzzy_opened = nil
      end
    end,
  })

  vim.schedule(function()
    require("telescope.builtin").find_files({
      cwd = dir,
      initial_mode = "insert",
    })
  end)
end

vim.api.nvim_create_autocmd("VimEnter", {
  group = dir_fuzzy_group,
  callback = function(data)
    open_dir_picker(data.buf, vim.fn.argc() == 1)
  end,
})

vim.api.nvim_create_autocmd("BufEnter", {
  group = dir_fuzzy_group,
  callback = function(data)
    if vim.v.vim_did_enter == 1 then
      open_dir_picker(data.buf, false)
    end
  end,
})

require("cheatsheet").setup({})
require("refjump").setup({})
require("smart-scrolloff").setup({ scrolloff_percentage = 0.2 })
