-- luacheck: globals vim
return function()
  -- Neovim's working directory can be in another repository.
  local toplevel = require("diffview.lib").get_current_view().adapter.ctx.toplevel
  vim.ui.input({ prompt = "Amend commit (empty=no-edit): " }, function(msg)
    -- nil means that the prompt was cancelled.
    if not msg then
      return
    end
    local args = { "git", "commit", "--amend" }
    if msg == "" then
      table.insert(args, "--no-edit")
    else
      table.insert(args, "-m")
      table.insert(args, msg)
    end
    vim.system(
      args,
      { cwd = toplevel, text = true },
      vim.schedule_wrap(function(out)
        if out.code == 0 then
          vim.notify("Amended", vim.log.levels.INFO)
          vim.cmd("DiffviewRefresh")
        else
          -- Git gives some reasons, such as nothing staged, on stdout.
          local reason = out.stderr ~= "" and out.stderr or out.stdout
          vim.notify("git commit --amend failed: " .. (reason or ""), vim.log.levels.ERROR)
        end
      end)
    )
  end)
end
