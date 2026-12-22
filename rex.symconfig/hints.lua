-- Stand-ins for kitty's hints kitten. Rex has no hint labels, so matches from
-- the end of the pane are listed in the command palette, newest first.

local panes = require("panes")

local TERMINAL = "com.superlogical.terminal"
local MAX_LINES = 300

-- `find(line)` returns the matches in a line.
local function pick(ctx, title, find)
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
  if #items == 0 then error("No matches in this pane", 0) end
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

local function find_backticked(line)
  local found = {}
  for text in line:gmatch("`+([^`]+)`+") do
    text = text:match("^%s*(.-)%s*$")
    if text ~= "" then found[#found + 1] = text end
  end
  return found
end

local function find_prs(line)
  local found = {}
  for number in line:gmatch("#(%d+)") do found[#found + 1] = "#" .. number end
  return found
end

-- Rex 1.0.1 has no method for pasting, so this types the text, marked as a paste
-- if the program asked for that.
local function paste(block_id, text)
  text = text:gsub("%c", "")
  local reply = panes.check(rex.block.call(TERMINAL, "modes", { block_id = block_id }))
  for _, mode in ipairs(reply.modes) do
    if mode.name == "bracketed_paste" and mode.set then
      text = "\27[200~" .. text .. "\27[201~"
    end
  end
  panes.check(rex.block.call(TERMINAL, "write", { block_id = block_id, data = text }))
end

rex.action({
  name = "open_url",
  title = "Open URL From Pane…",
  category = "Pane",
  run = function(ctx)
    local url = pick(ctx, "Open URL", find_urls)
    if url then rex.client.queue("client.url.open", { url = url }) end
  end,
})

rex.action({
  name = "paste_backticked",
  title = "Paste Backticked Text From Pane…",
  category = "Pane",
  run = function(ctx)
    local text = pick(ctx, "Paste", find_backticked)
    if text then
      paste(ctx.block_id, text)
    end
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
    if not repo then error("No GitHub repository for " .. (cwd or "this pane"), 0) end
    local pr = pick(ctx, "Open PR in " .. repo, find_prs)
    if pr then
      rex.client.queue("client.url.open", {
        url = "https://github.com/" .. repo .. "/pull/" .. pr:sub(2),
      })
    end
  end,
})
