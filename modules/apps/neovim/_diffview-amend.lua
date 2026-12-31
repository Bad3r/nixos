-- luacheck: globals vim
return function()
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
      { text = true },
      vim.schedule_wrap(function(out)
        if out.code == 0 then
          vim.notify("Amended", vim.log.levels.INFO)
          vim.cmd("DiffviewRefresh")
        else
          vim.notify("git commit --amend failed: " .. (out.stderr or ""), vim.log.levels.ERROR)
        end
      end)
    )
  end)
end
