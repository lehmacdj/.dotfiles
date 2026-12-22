-- Makes cmd+h/j/k/l move between nvim splits, and on to the neighboring kitty
-- or Rex split when there is no nvim split left in that direction.
--
-- The terminal halves are in kitty.symconfig/windowing.conf and
-- rex.symconfig/navigation.lua: the terminal handles these keys itself unless
-- nvim has announced that it's running in the focused split, which we do below.
--
-- This isn't knubie/vim-kitty-navigator, which works the same way, because:
-- - it runs `kitten @ ls` and waits for it on every move, even between nvim
--   splits
-- - it refuses to leave a maximized (stack layout) window, while cmd+h/j/k/l
--   elsewhere go back to the splits layout and then move

local directions = { h = 'left', j = 'down', k = 'up', l = 'right' }

-- Each terminal has:
-- - focus_command: the command that moves to the next split in a direction. It
--   does the same as cmd+h/j/k/l outside nvim.
-- - announcement: the escape code that says whether nvim is running. An escape
--   code means that starting and quitting nvim doesn't wait on another process.
local terminals = {
  kitty = {
    focus_command = function(direction)
      local action = 'combine : goto_layout splits : neighboring_window ' .. direction
      return { 'kitten', '@', 'action', action }
    end,
    announcement = function(running)
      return ('\27]1337;SetUserVar=IS_NVIM=%s\7'):format(vim.base64.encode(tostring(running)))
    end,
  },
  Rex = {
    focus_command = function(direction)
      local dir = vim.env.REX_BIN_DIR
      return { dir and dir .. '/rex' or 'rex', 'focus', direction }
    end,
    -- Rex's Program Status Protocol
    announcement = function(running)
      return ('\27]7501;state=%s:id=nvim:app=nvim\7'):format(running and 'idle' or 'clear')
    end,
  },
}

-- Moving out of nvim needs to reach the terminal. When it can't (e.g. over ssh)
-- announce nothing, so the terminal keeps handling the keys.
local terminal_name = vim.env.REX_BLOCK and 'Rex' or vim.env.KITTY_LISTEN_ON and 'kitty'
if not terminal_name then return end
local terminal = terminals[terminal_name]

local function focus_terminal_split(direction)
  vim.system(terminal.focus_command(direction), {}, function(result)
    if result.code == 0 then return end
    vim.schedule(function()
      vim.notify(
        ("Couldn't move to the %s split: %s"):format(terminal_name, vim.trim(result.stderr)),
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
  focus_terminal_split(directions[key])
end

for key, direction in pairs(directions) do
  -- every mode, because the terminal no longer handles the keys in any of them
  vim.keymap.set({ '', '!', 't' }, '<D-' .. key .. '>', function()
    navigate(key)
  end, { desc = 'Go to the split ' .. direction .. ' (nvim or terminal)' })
end

local function announce(running)
  vim.api.nvim_ui_send(terminal.announcement(running))
end

local group = vim.api.nvim_create_augroup('split_navigation', {})
vim.api.nvim_create_autocmd({ 'UIEnter', 'VimResume' }, {
  group = group,
  callback = function() announce(true) end,
})
vim.api.nvim_create_autocmd({ 'VimLeavePre', 'VimSuspend' }, {
  group = group,
  callback = function() announce(false) end,
})
