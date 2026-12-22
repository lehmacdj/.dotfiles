-- Lets the terminal bring nvim back after it restarts, with the same files,
-- splits, tabs and cursor positions.
--
-- This keeps a session file up to date and tells the terminal to run
-- `nvim -S <file>` using the Program Resume Protocol (OSC 7577):
-- https://www.superlogical.com/rex/docs/build/program-resume.md
-- Rex only runs it because of the resume.trust.nvim rule in
-- rex.symconfig/init.lua, which has to name the same directory as below.

local token = vim.env.OSC7577_TOKEN
if not token then return end
-- Whoever has the token can choose what the terminal runs. The protocol says to
-- keep it from child processes, which nvim would bring back itself.
vim.env.OSC7577_TOKEN = nil

-- Only for these files, because old ones are deleted. Sessions saved by hand
-- belong somewhere else.
local directory = vim.fn.stdpath('state') .. '/terminal-resume'
-- An nvim that sits untouched for longer than this loses its session file, so
-- it's more than the 30 days that the protocol suggests.
local max_age_days = 90
local save_interval_ms = 2000

local session_file

local function save()
  -- :mksession isn't allowed in the command-line window
  if vim.fn.getcmdwintype() ~= '' then return end
  local options, this_session = vim.o.sessionoptions, vim.v.this_session
  -- Restoring a terminal buffer runs its command again, which may not be safe
  vim.opt.sessionoptions:remove('terminal')
  -- nvim can be killed at any time, so never leave a half-written session
  local partial = session_file .. '.partial'
  local ok, err = pcall(vim.cmd, 'silent mksession! ' .. vim.fn.fnameescape(partial))
  vim.o.sessionoptions, vim.v.this_session = options, this_session
  if ok then ok, err = vim.uv.fs_rename(partial, session_file) end
  if not ok then
    vim.notify_once("Couldn't save the session for resuming: " .. err, vim.log.levels.WARN)
  end
end

local function report()
  local argv = vim.tbl_map(vim.base64.encode, { 'nvim', '-S', session_file })
  -- This process is nvim's server. The terminal runs its parent, the TUI.
  local body = ('pid=%d:time=%d:argv=%s'):format(
    vim.uv.os_getppid(), os.time(), table.concat(argv, ','))
  local mac = vim.fn.sha256(body .. ':' .. token)
  vim.api.nvim_ui_send(('\27]7577;%s:mac=%s\27\\'):format(body, mac))
end

local function delete_old_sessions()
  local oldest = os.time() - max_age_days * 24 * 60 * 60
  for name in vim.fs.dir(directory) do
    local path = directory .. '/' .. name
    local stat = vim.uv.fs_stat(path)
    if stat and stat.mtime.sec < oldest then vim.uv.fs_unlink(path) end
  end
end

local group = vim.api.nvim_create_augroup('terminal_resume', {})

vim.api.nvim_create_autocmd('UIEnter', {
  group = group,
  once = true,
  callback = function()
    vim.fn.mkdir(directory, 'p', tonumber('700', 8))
    delete_old_sessions()
    -- a resumed nvim keeps using the file it was started from
    if vim.fs.dirname(vim.v.this_session) == directory then
      session_file = vim.v.this_session
    else
      session_file = ('%s/%d-%d.vim'):format(directory, os.time(), vim.fn.getpid())
    end
    save()
    report()
  end,
})

-- Save while nvim is running rather than when it exits, because a crash or
-- reboot gives no chance to. CursorHold follows nearly every change to the
-- layout and never fires while idle, unlike a repeating timer.
local save_pending = false
vim.api.nvim_create_autocmd('CursorHold', {
  group = group,
  callback = function()
    if save_pending or not session_file then return end
    save_pending = true
    vim.defer_fn(function()
      save_pending = false
      save()
    end, save_interval_ms)
  end,
})

vim.api.nvim_create_autocmd('VimLeavePre', {
  group = group,
  callback = function()
    -- Keep the file when the terminal restarts, which is when it's needed, and on
    -- :restart, which can pass the same -S again. v:exitreason is "quit" even
    -- when nvim is killed. But then either nvim got a signal itself (v:dying) or
    -- the TUI is already gone. The terminal forgets the command by itself.
    local user_quit = vim.v.exitreason == 'quit'
      and vim.v.dying == 0
      and #vim.api.nvim_list_uis() > 0
    if session_file and user_quit then
      vim.uv.fs_unlink(session_file)
    end
  end,
})
