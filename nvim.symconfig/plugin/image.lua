-- image.nvim calls ioctl(TIOCGWINSZ) on fd 1 and writes Kitty graphics there.
-- Neovim's TUI forwards its stderr to the server's stdio, so hosts that spawn
-- $EDITOR with a non-tty stderr (e.g. agy's Ctrl-G) leave fd 1 as a non-tty.
if vim.uv.guess_handle(1) ~= "tty" then return end

local image = require("image")
image.setup {
  backend = "kitty",
  kitty_method = "normal",
  integrations = {
    markdown = {
      download_remote_images = false,
      resolve_image_path = function (document_path, image_path, fallback)
        -- image_path may be surrounded by <> in markdown; this is not
        -- handled by the default resolver
        local stripped_path = image_path:match("^<(.+)>$") or image_path
        -- Skip PDFs: multi-page PDFs cause ImageMagick to produce
        -- numbered output files (e.g. -source-0.png, -source-1.png)
        -- instead of the single file the plugin expects, crashing it
        if stripped_path:match("%.pdf$") then return nil end
        return fallback(document_path, stripped_path)
      end
    },
  },
}

vim.api.nvim_create_autocmd("FileType", {
  group = vim.api.nvim_create_augroup("my_markdown_image", { clear = true }),
  pattern = "markdown",
  callback = function(event)
    -- Previewing image-heavy notes is expensive. Enable it on demand.
    image.disable()
    local opts = { buffer = event.buf }
    vim.keymap.set("n", "[op", image.disable, opts)
    vim.keymap.set("n", "]op", image.enable, opts)
    vim.keymap.set("n", "yop", function()
      if image.is_enabled() then image.disable() else image.enable() end
    end, opts)
  end,
})
