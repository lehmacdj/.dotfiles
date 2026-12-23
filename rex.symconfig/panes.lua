-- Pane actions that kitty's splits layout has and Rex doesn't.

local M = {}

local TERMINAL = "com.superlogical.terminal"

local function check(result, err)
  if result == nil then error(err, 0) end
  return result
end
M.check = check

function M.focused(ctx)
  if ctx.block_id == nil then error("No focused pane", 0) end
  return ctx.block_id
end

-- The directory of the pane's foreground program, or nil.
function M.cwd(block_id)
  local reply = rex.block.call(TERMINAL, "process", { block_id = block_id })
  return reply and reply.foreground and reply.foreground.cwd
end

local function first_leaf(node)
  while node.split do node = node.split.before end
  return node.block_id
end

-- Finds a pane in the current layouts. Returns its layer, its node, and the
-- splits above it, outermost first. Each is { split, node, side }.
local function locate(block_id)
  local view = check(rex.session.view({}))
  local function search(node, path)
    if node.block_id == block_id then return node, path end
    if not node.split then return nil end
    for _, side in ipairs({ "before", "after" }) do
      path[#path + 1] = { split = node.split, node = node, side = side }
      local found = search(node.split[side], path)
      if found then return found, path end
      path[#path] = nil
    end
  end
  for _, window in ipairs(view.windows or {}) do
    for _, layer in ipairs(window.layers or {}) do
      if layer.layout then
        local node, path = search(layer.layout, {})
        if node then return { window = window, layer = layer, node = node, path = path } end
      end
    end
  end
  error("The pane isn't in a tab", 0)
end

local function set_ratio(split, ratio)
  check(rex.session.resize_pane({
    direction = split.direction,
    before_block_id = first_leaf(split.before),
    after_block_id = first_leaf(split.after),
    ratio = math.max(0.02, math.min(0.98, ratio)),
  }))
end

-- == Resizing ================================================================

-- Moves the closest divider on the axis by a number of cells: right or down, or
-- the other way if it's negative. With `grow`, makes the pane larger instead.
local function resize(ctx, axis, cells, grow)
  local block_id = M.focused(ctx)
  local at = locate(block_id)
  for i = #at.path, 1, -1 do
    local step = at.path[i]
    if step.split.direction == axis then
      local size = check(rex.block.call(TERMINAL, "size", { block_id = block_id }))
      local horizontal = axis == "horizontal"
      local pane_cells = horizontal and size.columns or size.rows
      local dimension = horizontal and 3 or 4
      -- cells across the whole split, from this pane's share of it
      local total = pane_cells * step.node.rect[dimension] / at.node.rect[dimension]
      local delta = cells / math.max(total, 1)
      if grow and step.side == "after" then delta = -delta end
      set_ratio(step.split, step.split.ratio + delta)
      return
    end
  end
end

rex.action({
  name = "move_divider",
  title = "Move Divider",
  category = "Pane",
  description = "Moves the pane's divider right or down by a number of cells, or left or up if it's negative.",
  args = { axis = "string", cells = "integer" },
  repeats = true,
  run = function(ctx, args) resize(ctx, args.axis, args.cells, false) end,
})

rex.action({
  name = "grow_pane",
  title = "Grow or Shrink Pane",
  category = "Pane",
  description = "Makes the pane larger by a number of cells, or smaller if it's negative.",
  args = { axis = "string", cells = "integer" },
  repeats = true,
  run = function(ctx, args) resize(ctx, args.axis, args.cells, true) end,
})

rex.action({
  name = "even_split",
  title = "Even Out Split",
  category = "Pane",
  run = function(ctx)
    local path = locate(M.focused(ctx)).path
    if #path > 0 then set_ratio(path[#path].split, 0.5) end
  end,
})

-- == Splitting ===============================================================

rex.action({
  name = "split_over",
  title = "Split Pane Down, Nearly Full Size",
  category = "Pane",
  run = function(ctx)
    local block_id = M.focused(ctx)
    check(rex.session.new_split({
      anchor_id = block_id,
      direction = "vertical",
      side = "after",
      ratio = 0.05,
      focus = true,
      layout = rex.layout.block({
        flavor = "com.superlogical.terminal.shell",
        options = { cwd = M.cwd(block_id) },
      }),
    }))
  end,
})

-- == Rearranging =============================================================

-- The direction `pane.split` with `direction = "auto"` would split a pane in:
-- side by side if it is wider than tall, in pixels rather than cells. That action
-- only makes new panes, and session.move_block has no "auto", so this repeats the
-- rule. Rex doesn't document it; it was inferred from splits Rex 1.0.1 made, which
-- were side by side at a width/height of 1.7 and stacked at 0.85.
local function auto_direction(block_id)
  local size = rex.block.call(TERMINAL, "size", { block_id = block_id })
  -- not a terminal, so its size is unknown: leave it to Rex's default
  if not size then return nil end
  local width = size.columns * size.cell_width_px
  local height = size.rows * size.cell_height_px
  return width > height and "horizontal" or "vertical"
end

-- Flips the split around the focused pane between side by side and stacked.
-- Rex can't change a split's direction, so this moves the sibling's panes one
-- at a time into a new split and rebuilds their layout there.
rex.action({
  name = "rotate_split",
  title = "Rotate Split",
  category = "Pane",
  run = function(ctx)
    local block_id = M.focused(ctx)
    local path = locate(block_id).path
    if #path == 0 then return end
    local parent = path[#path]
    local sibling_side = parent.side == "before" and "after" or "before"
    local sibling = parent.split[sibling_side]

    local function place(moved, anchor, direction, side, ratio)
      check(rex.session.move_block({
        block_id = moved,
        anchor_block_id = anchor,
        direction = direction,
        side = side,
        ratio = ratio,
      }))
    end
    -- `node`'s first pane is already in place and has all of node's space
    local function rebuild(node)
      if not node.split then return end
      local split = node.split
      place(first_leaf(split.after), first_leaf(split.before), split.direction, "after", split.ratio)
      rebuild(split.before)
      rebuild(split.after)
    end

    local flipped = parent.split.direction == "horizontal" and "vertical" or "horizontal"
    place(first_leaf(sibling), block_id, flipped, sibling_side, parent.split.ratio)
    rebuild(sibling)
    check(rex.session.focus_block({ block_id = block_id }))
  end,
})

rex.action({
  name = "swap_pane",
  title = "Swap Pane With…",
  category = "Pane",
  run = function(ctx)
    local block_id = M.focused(ctx)
    local items = {}
    for _, block in ipairs(locate(block_id).layer.blocks or {}) do
      if block.block_id ~= block_id then
        local title = rex.block.call(TERMINAL, "title", { block_id = block.block_id })
        items[#items + 1] = {
          id = block.block_id,
          title = title and title.title ~= "" and title.title or block.label,
          subtitle = M.cwd(block.block_id),
          icon = "terminal",
        }
      end
    end
    if #items == 0 then return end
    -- with two panes there is nothing to choose
    local other = #items == 1 and items[1].id or rex.ui.pick({ title = "Swap with", items = items })
    if other then
      check(rex.session.swap_blocks({ block_id = block_id, other_block_id = other }))
    end
  end,
})

-- Rex's own pane.move_to_tab only lists the existing tabs, and can't be extended.
-- Moving to a new tab is a separate action, pane.move_to_new_tab. This offers
-- both in one list, at the cost of rebuilding Rex's list of tabs here.
rex.action({
  name = "move_pane_to_tab",
  title = "Move Pane to New or Existing Tab…",
  category = "Pane",
  run = function(ctx)
    local block_id = M.focused(ctx)
    local at = locate(block_id)
    local items, anchors = {}, {}
    -- a pane that is alone in its tab already has a tab of its own
    if #at.path > 0 or #at.window.layers > 1 then
      items[1] = { id = "new", title = "New Tab", icon = "plus" }
    end
    for i, window in ipairs(check(rex.session.view({})).windows or {}) do
      local anchor = window.focused_block_id
      if anchor and window.window_id ~= at.window.window_id then
        local title = window.label
        -- tabs without a name of their own are labelled like "Window d7d1d090"
        if not title or title == "" or title:match("^Window %x+$") then
          local reply = rex.block.call(TERMINAL, "title", { block_id = anchor })
          if reply and reply.title ~= "" then title = reply.title end
        end
        anchors[window.window_id] = anchor
        items[#items + 1] = {
          id = window.window_id,
          title = title,
          subtitle = M.cwd(anchor),
          detail = "Tab " .. i,
          icon = "terminal",
        }
      end
    end
    if #items == 0 then return end

    local target = rex.ui.pick({ title = "Move pane to", items = items })
    if target == "new" then
      rex.client.queue("pane.move_to_new_tab")
    elseif target then
      check(rex.session.move_block({
        block_id = block_id,
        anchor_block_id = anchors[target],
        direction = auto_direction(anchors[target]),
      }))
      -- the server's switch to the tab doesn't give it keyboard focus in the app
      -- (see new_home_tab below)
      rex.client.queue("session.select", {
        session_id = ctx.session_id,
        window_id = target,
      })
    end
  end,
})

-- == Tabs and font ===========================================================

-- Like kitty, tabs start in the home directory and only splits keep the current
-- one. Rex's own client.tab.new starts in the focused pane's directory, and
-- Rex 1.0.1 has no setting for that (default_folder only covers new sessions).
--
-- The app has to do the switching: with `focus = true` the server makes the tab
-- active, but the app doesn't give it keyboard focus. The app silently ignores
-- session.select for a tab it hasn't loaded yet, and nothing reports when it has,
-- so a script asks until the tab is active. It runs outside the action, because
-- the app may not be able to switch while it waits for the action to return.
local select_window = [=[
local target = { session_id = rex.args.session, window_id = rex.args.window }
for i = 1, 500 do
  rex.client.queue("session.select", target)
  local view = rex.session.view({ session_id = target.session_id })
  if not view or view.active_window_id == target.window_id then return end
end
error("Rex didn't switch to the new tab", 0)
]=]

rex.action({
  name = "new_home_tab",
  title = "New Tab in Home Directory",
  category = "Tab",
  run = function(ctx)
    local window = check(rex.session.new_window({
      session_id = ctx.session_id,
      -- without an app, such as from the CLI, only the server can switch
      focus = ctx.client_id == nil,
      layout = rex.layout.block({
        flavor = "com.superlogical.terminal.shell",
        options = { cwd = os.getenv("HOME") },
      }),
    }))
    if ctx.client_id then
      check(rex.exec.start({
        -- the server that runs this is the rex binary, which may not be on PATH
        "/bin/sh", "-c", 'exec "$(ps -o comm= -p $PPID)" "$@"', "sh",
        "-C", ctx.client_id, "do", "-s", ctx.session_id, "-e", select_window,
        "session=" .. ctx.session_id, "window=" .. window.window_id,
      }, { detach = true }))
    end
  end,
})

-- Switches to the previously active tab, so pressing it twice comes back.
rex.action({
  name = "last_tab",
  title = "Go to Last Active Tab",
  category = "Tab",
  run = function(ctx)
    local window_id = check(rex.session.view({})).active_window_id
    check(rex.call("focus_history.reverse", {
      session_id = ctx.session_id,
      not_window_id = window_id,
    }))
  end,
})

-- Rex changes the size a point at a time; kitty.conf uses steps of 2.
rex.action({
  name = "font_step",
  title = "Change Font Size by 2",
  category = "View",
  args = { action = "string" },
  repeats = true,
  run = function(_, args)
    rex.client.queue(args.action)
    rex.client.queue(args.action)
  end,
})

return M
