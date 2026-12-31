-- luacheck: globals vim
return function()
  vim.ui.input({ prompt = "Commit message: " }, function(msg)
    if not msg or msg == "" then
      return
    end
    vim.system(
      { "git", "commit", "-m", msg },
      { text = true },
      vim.schedule_wrap(function(out)
        if out.code == 0 then
          vim.notify("Committed", vim.log.levels.INFO)
          vim.cmd("DiffviewRefresh")
        else
          vim.notify("git commit failed: " .. (out.stderr or ""), vim.log.levels.ERROR)
        end
      end)
    )
  end)
end
