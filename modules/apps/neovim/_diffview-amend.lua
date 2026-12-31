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
          -- Git refuses an amend that would leave the commit empty. It then
          -- prints the status on stdout and the reason on stderr.
          local reason = vim.trim((out.stderr or "") .. "\n" .. (out.stdout or ""))
          vim.notify("git commit --amend failed: " .. reason, vim.log.levels.ERROR)
        end
      end)
    )
  end)
end
