-- Stand-ins for kitty's hints kitten. Rex has no hint labels, so matches from
-- the end of the pane are listed in the command palette, newest first.

local code_hints = require("code_hints")
local panes = require("panes")

local TERMINAL = "com.superlogical.terminal"
local MAX_LINES = 300

-- Rex keeps action errors on screen until dismissed. A floating terminal
-- closes when its command exits, without taking focus or clearing other notices.
local function notice(message)
  -- Clear the login banner and hide the cursor before printing.
  local show = [[
    printf '\033[?25l\033[2J\033[H\033[1m %s\033[0m' "$1"
    exec sleep 2
  ]]
  panes.check(rex.session.new_layer({
    bounds = { 0.60, 0.02, 0.38, 0.10 },
    focus = false,
    layout = rex.layout.block({
      flavor = "com.superlogical.terminal.shell",
      options = {
        shell = "none",
        command = { "/bin/sh", "-c", show, "sh", message },
      },
    }),
  }))
end

-- `find(line)` returns the matches in a line.
local function pick(ctx, title, find, empty)
  local reply = panes.check(rex.block.call(TERMINAL, "format", {
    block_id = panes.focused(ctx),
    unwrap = true,
    trim = true,
  }))
  local lines = {}
  for line in (reply.content .. "\n"):gmatch("(.-)\r?\n") do lines[#lines + 1] = line end

  local items, seen = {}, {}
  for i = #lines, math.max(1, #lines - MAX_LINES), -1 do
    for _, match in ipairs(find(lines[i])) do
      if not seen[match] then
        seen[match] = true
        items[#items + 1] = { id = match, title = match }
      end
    end
  end
  if #items == 0 then return notice(empty) end
  return rex.ui.pick({ title = title, items = items })
end

local function find_urls(line)
  local urls = {}
  for url in line:gmatch("%a[%w+.-]*://[^%s<>\"'`]+") do
    url = url:gsub("[.,;:!?]+$", "")
    -- a closing bracket only belongs to the URL if it was opened in it
    if not url:find("(", 1, true) then url = url:gsub("%).*$", "") end
    if not url:find("[", 1, true) then url = url:gsub("%].*$", "") end
    urls[#urls + 1] = url
  end
  return urls
end

local function find_prs(line)
  local found = {}
  for number in line:gmatch("#(%d+)") do found[#found + 1] = "#" .. number end
  return found
end

local function pane_code_hints(block_id)
  local reply, err = rex.block.call(TERMINAL, "format", {
    block_id = block_id,
    format = "vt",
    unwrap = true,
    trim = true,
  })
  if not reply or not reply.content then return {}, nil, err end
  local proc = rex.block.call(TERMINAL, "process", { block_id = block_id })
  local fg = proc and proc.foreground
  local agent = fg and (fg.name or fg.argv0)
  local size = rex.block.call(TERMINAL, "size", { block_id = block_id })
  local cols = size and size.columns
  return code_hints.extract(reply.content, { agent = agent, columns = cols }), agent
end

local function format_code_item(id, entry, source_label)
  local text = entry.text
  local first, rest = text:match("^([^\n]*)\n(.*)$")
  local detail
  if first then
    local line_count = 1
    for _ in text:gmatch("\n") do line_count = line_count + 1 end
    local lines_label = line_count .. " lines"
    detail = source_label and (source_label .. " · " .. lines_label) or lines_label
    local summary = rest:gsub("%s*\n%s*", " ↵ ")
    if #summary > 400 then summary = summary:sub(1, 397) .. "…" end
    return {
      id = id,
      title = first ~= "" and first or "(blank line)",
      subtitle = summary,
      detail = detail,
      icon = "code",
    }
  end
  return {
    id = id,
    title = text,
    detail = source_label,
    icon = entry.kind == "block" and "code" or "terminal",
  }
end

local function pick_code(ctx, title, include_siblings)
  local focused = panes.focused(ctx)
  local sources = { { block_id = focused, label = nil } }
  if include_siblings then
    for _, block in ipairs(panes.siblings(focused)) do
      sources[#sources + 1] = { block_id = block.block_id, label = block.label }
    end
  end

  local items, values, seen = {}, {}, {}
  local focused_error
  for _, src in ipairs(sources) do
    local extracted, agent, err = pane_code_hints(src.block_id)
    if src.block_id == focused then focused_error = err end
    local label = nil
    if src.label ~= nil then
      label = agent and agent ~= "" and agent or src.label
    end
    for _, entry in ipairs(extracted) do
      if not seen[entry.text] then
        seen[entry.text] = true
        local id = tostring(#items + 1)
        values[id] = entry.text
        items[#items + 1] = format_code_item(id, entry, label)
      end
    end
  end

  if #items == 0 then
    -- A failed read of the focused pane needn't hide matches in siblings.
    if focused_error then error(focused_error, 0) end
    local where = include_siblings and "tab" or "pane"
    return notice("No code or commands in this " .. where)
  end
  local chosen = rex.ui.pick({ title = title, items = items })
  return chosen and values[chosen] or nil
end

-- Rex has no method for pasting, so this types the text, marked as a paste if
-- the program asked for that. Keeps newlines and tabs inside bracketed paste;
-- strips ESC and other control chars so pasted text can't break out of it.
local function paste(block_id, text)
  text = text:gsub("\r\n", "\n"):gsub("\r", "\n")
  text = text:gsub("[%z\1-\8\11-\31\127]", "")
  local bracketed = false
  local reply = panes.check(rex.block.call(TERMINAL, "modes", { block_id = block_id }))
  for _, mode in ipairs(reply.modes) do
    if mode.name == "bracketed_paste" and mode.set then
      bracketed = true
      break
    end
  end
  if bracketed then
    text = "\27[200~" .. text .. "\27[201~"
  else
    -- Without bracketed paste, newlines would execute each line immediately.
    text = text:gsub("\n+", " ")
  end
  panes.check(rex.block.call(TERMINAL, "write", { block_id = block_id, data = text }))
end

local function copy_to_clipboard(text)
  local res, err = rex.exec({ "/usr/bin/pbcopy" }, { stdin = text, timeout = 2 })
  if not res then error("pbcopy failed: " .. tostring(err), 0) end
  if not res.ok then error("pbcopy exited with code " .. tostring(res.code), 0) end
end

rex.action({
  name = "open_url",
  title = "Open URL From Pane…",
  category = "Pane",
  run = function(ctx)
    local url = pick(ctx, "Open URL", find_urls, "No URLs in this pane")
    if url then rex.client.queue("client.url.open", { url = url }) end
  end,
})

rex.action({
  name = "paste_backticked",
  title = "Paste Code or Command From Tab…",
  category = "Pane",
  run = function(ctx)
    local text = pick_code(ctx, "Paste", true)
    if text then paste(panes.focused(ctx), text) end
  end,
})

rex.action({
  name = "copy_code",
  title = "Copy Code or Command From Pane…",
  category = "Pane",
  run = function(ctx)
    local text = pick_code(ctx, "Copy", false)
    if text then copy_to_clipboard(text) end
  end,
})

-- The GitHub repo of a directory, from jj or else git.
local function github_repo(cwd)
  local path = "/opt/homebrew/bin:/usr/local/bin:" .. (os.getenv("PATH") or "/usr/bin:/bin")
  for _, command in ipairs({
    { "/usr/bin/env", "jj", "git", "remote", "list" },
    { "/usr/bin/env", "git", "config", "--get", "remote.origin.url" },
  }) do
    local result = rex.exec(command, { cwd = cwd, timeout = 2, env = { PATH = path } })
    if result and result.ok then
      local repo = result.stdout:match("github%.com[:/]([^/%s]+/[^/%s]+)")
      if repo then return (repo:gsub("%.git$", "")) end
    end
  end
end

rex.action({
  name = "open_github_pr",
  title = "Open GitHub PR From Pane…",
  category = "Pane",
  run = function(ctx)
    local cwd = panes.cwd(panes.focused(ctx))
    local repo = cwd and github_repo(cwd)
    if not repo then return notice("No GitHub repository for this pane") end
    local pr = pick(ctx, "Open PR in " .. repo, find_prs,
      "No PR numbers in this pane")
    if pr then
      rex.client.queue("client.url.open", {
        url = "https://github.com/" .. repo .. "/pull/" .. pr:sub(2),
      })
    end
  end,
})
