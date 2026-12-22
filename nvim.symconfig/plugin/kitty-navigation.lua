-- Makes cmd+h/j/k/l move between nvim splits, and on to the neighboring kitty
-- split when there is no nvim split left in that direction.
--
-- The kitty half is in kitty.symconfig/windowing.conf: kitty handles these keys
-- itself unless the window's IS_NVIM variable is set, which we do below.
--
-- This isn't knubie/vim-kitty-navigator, which works the same way, because:
-- - it runs `kitten @ ls` and waits for it on every move, even between nvim
--   splits
-- - it refuses to leave a maximized (stack layout) window, while cmd+h/j/k/l
--   elsewhere go back to the splits layout and then move

-- Moving out of nvim needs kitty's remote control socket. Without one (e.g. over
-- ssh) leave IS_NVIM unset, so kitty keeps handling the keys.
if not vim.env.KITTY_LISTEN_ON then return end

local directions = { h = 'left', j = 'down', k = 'up', l = 'right' }

local function focus_kitty_split(direction)
  -- same action as the cmd+h/j/k/l mappings in windowing.conf
  local action = 'combine : goto_layout splits : neighboring_window ' .. direction
  vim.system({ 'kitten', '@', 'action', action }, {}, function(result)
    if result.code == 0 then return end
    vim.schedule(function()
      vim.notify(
        "Couldn't move to the kitty split: " .. vim.trim(result.stderr),
        vim.log.levels.ERROR
      )
    end)
  end)
end

local function navigate(key)
  -- nvim can't sensibly change windows while a command line is being typed
  if vim.fn.mode() ~= 'c' then
    local before = vim.api.nvim_get_current_win()
    vim.cmd.wincmd(key)
    if vim.api.nvim_get_current_win() ~= before then
      -- don't carry insert mode over into a different buffer
      vim.cmd.stopinsert()
      return
    end
  end
  focus_kitty_split(directions[key])
end

for key, direction in pairs(directions) do
  -- every mode, because kitty no longer handles the keys in any of them
  vim.keymap.set({ '', '!', 't' }, '<D-' .. key .. '>', function()
    navigate(key)
  end, { desc = 'Go to the split ' .. direction .. ' (nvim or kitty)' })
end

-- Uses an escape code instead of `kitten @ set-user-vars` so that starting and
-- quitting nvim doesn't wait on another process.
local function set_is_nvim(value)
  vim.api.nvim_ui_send(
    ('\27]1337;SetUserVar=IS_NVIM=%s\7'):format(vim.base64.encode(value))
  )
end

local group = vim.api.nvim_create_augroup('kitty_navigation', {})
vim.api.nvim_create_autocmd({ 'UIEnter', 'VimResume' }, {
  group = group,
  callback = function() set_is_nvim('true') end,
})
vim.api.nvim_create_autocmd({ 'VimLeavePre', 'VimSuspend' }, {
  group = group,
  callback = function() set_is_nvim('false') end,
})
