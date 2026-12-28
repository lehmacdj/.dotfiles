-- Rex config that mirrors ../kitty.symconfig.
-- Docs: https://www.superlogical.com/rex/docs/customize/config
--
-- Rex reads bindings and actions from this file, but keeps fonts, colors and
-- other appearance settings in the app. Run "Apply Kitty Look" from the command
-- palette (cmd+shift+p) once per machine to set those; see look.lua.
--
-- After editing: `rex config check`, then `rex config reload`.

require("look")
require("panes")
require("navigation") -- cmd+h/j/k/l
require("scrollback")
require("hints")
require("delayed_key")

local bind = rex.bind

-- == Scrollback ==============================================================
-- cmd+up and cmd+down jump between prompts by default. kitty's keys for that,
-- cmd+shift+p and cmd+shift+n, open the palette and a new window. A
-- jump bound to them ran their default instead: Rex seems to fall through to it
-- when it can't jump, unless rex.unbind removes it.
-- For plain scrollback, use Rex's own find (cmd+f) and copy mode (cmd+shift+c).
bind("cmd+shift+y", "show_scrollback")
bind("cmd+shift+k", "show_last_output")

-- == Keyboard ================================================================
-- Some CLI apps take raw keyboard input but don't treat ctrl+[ as escape
bind("ctrl+[", "pane.send_key", { key = "escape" })
bind("shift+backspace", "pane.send_key", { key = "backspace" })
-- Under xterm's modifyOtherKeys, which apps such as vim opt in to, Rex sends
-- shift+space as CSI 27;2;32~, and some apps don't read that as a space.
-- kitty has no modifyOtherKeys, so it always sends a plain space.
bind("shift+space", "pane.send_key", { key = "space" })
bind("alt+enter", "delayed_key")

-- == Hints ===================================================================
bind("cmd+o", "open_url")
bind("cmd+g", "open_github_pr")
bind("cmd+b", "paste_backticked")
bind("cmd+shift+b", "copy_code")

-- == Font size ===============================================================
bind("cmd+shift+=", "font_step", { action = "client.font.increase" })
bind("cmd+shift+-", "font_step", { action = "client.font.decrease" })
bind("cmd+0", "client.font.reset")

-- == Sessions and windows ====================================================
-- Asks which host to use. By default cmd+n creates a local session without
-- asking, and session.new.on_host is cmd+alt+n.
bind("cmd+n", "session.new.on_host")
-- Opens a new window and prompts for an existing session. Queueing
-- session.switch directly attaches the picker to the old window before the new
-- one is key, so run it from a detached CLI call once the new window is up.
rex.action({
  name = "new_window_session",
  title = "New Window With Session…",
  category = "Window",
  run = function(ctx)
    rex.client.queue("client.window.new")
    if ctx.client_id then
      local ok, err = rex.exec.start({
        "/bin/sh", "-c", 'exec "$(ps -o comm= -p $PPID)" "$@"', "sh",
        "-C", ctx.client_id, "do",
        "-e", 'rex.sleep(0.15); rex.client.queue("session.switch")',
      }, { detach = true })
      if ok == nil then error(err, 0) end
    end
  end,
})
bind("cmd+shift+n", "new_window_session")

-- == Tabs ====================================================================
-- cmd+1 to cmd+9 already go to tabs by default. Binding them would hide the
-- tab number hints.
bind("cmd+t", "new_home_tab")
bind("ctrl+tab", "last_tab")
bind("cmd+ctrl+]", "client.tab.move.forward")
bind("cmd+ctrl+[", "client.tab.move.backward")
bind("cmd+s", "client.tab.rename")
bind("cmd+ctrl+t", "move_pane_to_tab")

-- == Splits ==================================================================
bind("cmd+d", "pane.split", { direction = "auto" })
bind("cmd+shift+d", "pane.split", { direction = "right" })
bind("cmd+ctrl+d", "pane.split", { direction = "down" })
-- like <C-z>, but the previous command keeps running
bind("cmd+z", "split_over")

bind("cmd+enter", "pane.zoom")
bind("cmd+shift+enter", "pane.zoom")

for key, direction in pairs({ h = "left", j = "down", k = "up", l = "right" }) do
  bind("cmd+ctrl+" .. key, "pane.move", { direction = direction })
end
-- I type this a lot on accident, and would rather it do nothing
bind("cmd+shift+h", function() return true end)

bind("cmd+r", "rotate_split")
bind("cmd+ctrl+e", "swap_pane")

-- == Resizing ================================================================
bind("cmd+.", "even_split")
-- Inconsistent on purpose: = and - read as "more" and "less", so they make the
-- focused pane taller or shorter. [ and ] point left and right, so they move the
-- divider that way whichever side of it is focused: [ grows a pane on the right.
bind("cmd+=", "grow_pane", { axis = "vertical", cells = 4 })
bind("cmd+-", "grow_pane", { axis = "vertical", cells = -4 })
bind("cmd+]", "move_divider", { axis = "horizontal", cells = 4 })
bind("cmd+[", "move_divider", { axis = "horizontal", cells = -4 })

-- Same keys as kitty's interactive resize: wider, narrower, taller, shorter,
-- reset. Escape or q leaves.
rex.mode("resize", { exclusive = true })
bind("cmd+ctrl+r", "client.mode.enter", { name = "resize" })
bind("resize/w", "grow_pane", { axis = "horizontal", cells = 1 })
bind("resize/n", "grow_pane", { axis = "horizontal", cells = -1 })
bind("resize/t", "grow_pane", { axis = "vertical", cells = 1 })
bind("resize/s", "grow_pane", { axis = "vertical", cells = -1 })
bind("resize/r", "pane.balance")
bind("resize/q", "client.mode.exit")

-- == Resuming programs after a restart =======================================
-- nvim reports this command, see nvim.symconfig/plugin/terminal-resume.lua. A
-- session file is a script, so only trust the directory nvim saves them in.
rex.set("resume.trust.nvim", {
  command = { "nvim", "-S", rex.match.under("~/.local/state/nvim/terminal-resume") },
})

-- == Closing =================================================================
bind("cmd+w", "pane.close")
bind("cmd+shift+w", "client.tab.close")
bind("cmd+ctrl+w", "client.window.close")

-- == Rex features whose default keys are taken above =========================
bind("cmd+shift+o", "session.switch") -- was cmd+k
