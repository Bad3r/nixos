-- luacheck: globals vim
return function()
  -- Neovim's working directory can be in another repository.
  local toplevel = require("diffview.lib").get_current_view().adapter.ctx.toplevel
  vim.ui.input({ prompt = "Commit message: " }, function(msg)
    if not msg or msg == "" then
      return
    end
    vim.system(
      { "git", "commit", "-m", msg },
      { cwd = toplevel, text = true },
      vim.schedule_wrap(function(out)
        if out.code == 0 then
          vim.notify("Committed", vim.log.levels.INFO)
          vim.cmd("DiffviewRefresh")
        else
          -- Git gives some reasons, such as nothing staged, on stdout.
          local reason = out.stderr ~= "" and out.stderr or out.stdout
          vim.notify("git commit failed: " .. (reason or ""), vim.log.levels.ERROR)
        end
      end)
    )
  end)
end
