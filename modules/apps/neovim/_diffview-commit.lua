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
          -- Git gives some reasons, such as nothing staged, on stdout, and the
          -- output of a pre-commit hook on stderr.
          local reason = vim.trim((out.stderr or "") .. "\n" .. (out.stdout or ""))
          vim.notify("git commit failed: " .. reason, vim.log.levels.ERROR)
        end
      end)
    )
  end)
end
