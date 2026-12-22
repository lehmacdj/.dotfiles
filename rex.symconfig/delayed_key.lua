-- Press enter after a delay, using the UI of kitty's delayed_key.py kitten.

local panes = require("panes")

local script = [=[
# init.lua may be reached through the ~/.config/rex symlink
exec python3 "$(cd "$1" && pwd -P)/delayed_key.py" "$2"
]=]

rex.action({
  name = "delayed_key",
  title = "Press Enter After a Delay…",
  category = "Pane",
  run = function(ctx)
    local config = os.getenv("XDG_CONFIG_HOME") or (os.getenv("HOME") .. "/.config")
    panes.check(rex.session.new_layer({
      bounds = { 0.15, 0.25, 0.7, 0.5 },
      focus = true,
      layout = rex.layout.block({
        flavor = "com.superlogical.terminal.shell",
        options = { command = { "sh", "-c", script, "sh", config .. "/rex", panes.focused(ctx) } },
      }),
    }))
  end,
})
