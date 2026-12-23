-- Appearance settings from kitty.conf, font.conf, solarized_dark.conf and
-- windowing.conf. Rex stores these in the app, so they're applied by running
-- this action rather than when the file loads.

local settings = {
  { "client.setting.terminal.typography.font", { value = "Hack Nerd Font Mono" } },
  { "client.setting.terminal.typography.size", { value = 14 } },
  { "client.setting.interface.appearance.scheme", { value = "dark" } },
  -- macos_titlebar_color background
  { "client.setting.interface.appearance.tint", { value = true } },
  -- tab bar like kitty's: horizontal and always there
  { "client.setting.interface.toolbar.layout", { value = "above" } },
  { "client.setting.interface.panes.density", { value = "compact" } },
  { "client.setting.interface.panes.headers", { value = "hidden" } },
  -- active_border_color none
  { "client.setting.interface.active_panes.active_border", { value = false } },
  -- inactive_text_alpha 0.5
  { "client.setting.interface.inactive_panes.content_opacity", { value = 50 } },
  { "client.setting.interface.splits_focus.autobalance", { value = false } },
  { "client.setting.terminal.cursor.blink", { value = "off" } },
  -- "Improve Text Contrast" lightens text colors that are close to the
  -- background, so Solarized's red, magenta and blue look washed out next to
  -- kitty. It skips symbols like ↑ and ▲, which then don't match nearby text.
  { "client.setting.terminal.colors.contrast", { value = false } },
  -- macos_option_as_alt left
  { "client.setting.terminal.keyboard.option", { value = "left_sends_alt" } },
  -- kitty's copy_on_select goes to a private buffer. Rex only has the system
  -- clipboard, so leave it off rather than overwrite the clipboard.
  { "client.setting.terminal.selection.copy_on_select", { value = false } },
  -- show the titles zsh/autoload/ui.zsh sets
  { "client.setting.terminal.titles.prefer_generated", { value = false } },
}

rex.action({
  name = "apply_kitty_look",
  title = "Apply Kitty Look",
  description = "Sets the font, Solarized Dark theme and other settings from kitty.conf.",
  category = "View",
  run = function()
    local config = os.getenv("XDG_CONFIG_HOME") or (os.getenv("HOME") .. "/.config")
    -- imports it as a custom theme and selects it
    rex.client.queue("client.theme.import", { path = config .. "/rex/themes/Kitty Solarized Dark" })
    for _, setting in ipairs(settings) do
      rex.client.queue(setting[1], setting[2])
    end
  end,
})
