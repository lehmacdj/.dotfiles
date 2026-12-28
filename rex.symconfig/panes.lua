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
function M.cwd(block_id, session_id)
  local reply = rex.block.call(TERMINAL, "process", {
    session_id = session_id,
    block_id = block_id,
  })
  return reply and reply.foreground and reply.foreground.cwd
end

local function first_leaf(node)
  while node.split do node = node.split.before end
  return node.block_id
end

-- Finds a pane in the current layouts. Returns its layer, its node, and the
-- splits above it, outermost first. Each is { split, node, side }.
local function locate(block_id, session_id)
  local view = check(rex.session.view({ session_id = session_id }))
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

-- Other blocks in the same tab layer as `block_id`.
function M.siblings(block_id)
  local found = {}
  local ok, at = pcall(locate, block_id)
  if not ok or not at then return found end
  for _, block in ipairs(at.layer.blocks or {}) do
    if block.block_id ~= block_id then
      found[#found + 1] = block
    end
  end
  return found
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
local function auto_direction(block_id, session_id)
  local size = rex.block.call(TERMINAL, "size", {
    session_id = session_id,
    block_id = block_id,
  })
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

local function find_window(view, window_id)
  for _, window in ipairs(view.windows or {}) do
    if window.window_id == window_id then return window end
  end
end

local function has_session(client, session_id)
  for _, sid in ipairs(client.session_ids or {}) do
    if sid == session_id then return true end
  end
  return false
end

-- Finds this app's client_id on a remote server. Inside an action for a remote
-- session, ctx.client_id is the app's client on the local server, while Rex
-- scopes client.perform("session.select", ...) to the server that sent it.
local function remote_client_id(ctx)
  local inspected = rex.client.inspect({ client_id = ctx.client_id })
  local label = inspected and inspected.client and inspected.client.info
    and inspected.client.info.label
  local list = rex.call("client.list")
  local fallback
  for _, c in ipairs(list and list.clients or {}) do
    local info = c.info
    if c.connection_state == "connected" and info and info.kind == "app" then
      local attached = ctx.session_id and has_session(c, ctx.session_id)
      if label and info.label == label then
        if attached then return c.client_id end
        fallback = fallback or c.client_id
      elseif not label and attached then
        fallback = fallback or c.client_id
      end
    end
  end
  return fallback
end

-- On a remote session, send client.perform through the session's server over
-- the app's already-open connection rather than spawning a CLI connection.
local function select_on_remote(ctx, session_id, window_id, wait_mode)
  local cid = remote_client_id(ctx)
  if not cid then
    if window_id then
      rex.session.focus_window({
        session_id = session_id,
        window_id = window_id,
      })
    end
    return
  end
  local target = { session_id = session_id }
  if window_id then target.window_id = window_id end
  if wait_mode == "session" then
    check(rex.call("client.perform", {
      client_id = cid,
      action = "session.select",
      args = target,
      timeout_ms = 6000,
    }))
    return
  end
  local deadline = os.time() + 5
  for _ = 1, 100 do
    check(rex.call("client.perform", {
      client_id = cid,
      action = "session.select",
      args = target,
      timeout_ms = 2000,
    }))
    local view = rex.session.view({ session_id = session_id })
    if not view or view.active_window_id == window_id
      or not find_window(view, window_id) then
      return
    end
    if os.time() >= deadline then break end
  end
  error("Rex didn't switch to the new tab", 0)
end

-- The app has to do the switching: with `focus = true` the server makes the tab
-- active, but the app doesn't give it keyboard focus. The app silently ignores
-- session.select for a tab it hasn't loaded yet, and nothing reports when it
-- has, so ask until the target is active. On a local session this runs outside
-- the action, because client.action and session.focus_window share the local
-- connection's ordered queue.
local select_local = [=[
local target = { session_id = rex.args.session }
if rex.args.window ~= "" then target.window_id = rex.args.window end
if rex.args.wait == "session" then
  for _ = 1, 200 do
    local list = rex.call("session.list_clients", {
      session_id = target.session_id,
    })
    if not list then return end
    for _, c in ipairs(list.clients or {}) do
      if c.client_id == rex.args.client then
        rex.sleep(0.05)
        rex.client.queue("session.select", target)
        return
      end
    end
    rex.sleep(0.02)
  end
  rex.client.queue("session.select", target)
  return
end
for _ = 1, 500 do
  rex.client.queue("session.select", target)
  local view = rex.session.view({ session_id = target.session_id })
  if not view or view.active_window_id == target.window_id then return end
  rex.sleep(0.01)
end
error("Rex didn't switch to the new tab", 0)
]=]

local function select_in_app(ctx, session_id, window_id, wait_mode)
  if not ctx.client_id then return end
  if ctx.server then
    select_on_remote(ctx, session_id, window_id, wait_mode)
    return
  end
  check(rex.exec.start({
    -- the server that runs this is the rex binary, which may not be on PATH
    "/bin/sh", "-c", 'exec "$(ps -o comm= -p $PPID)" "$@"', "sh",
    "-C", ctx.client_id, "do", "-s", session_id, "-e", select_local,
    "session=" .. session_id,
    "window=" .. (window_id or ""),
    "client=" .. ctx.client_id,
    "wait=" .. (wait_mode or "window"),
  }, { detach = true }))
end

-- Prefers the window's focused block if it is tiled, so a floating overlay
-- (like the scrollback pager) doesn't get split when moving a pane into a tab.
local function tiled_anchor(window)
  local tiled = window.layers and window.layers[1]
  if not tiled or not tiled.layout then return window.focused_block_id end
  for _, block in ipairs(tiled.blocks or {}) do
    if block.block_id == window.focused_block_id then
      return window.focused_block_id
    end
  end
  return first_leaf(tiled.layout)
end

local function window_title(window, anchor, session_id, index)
  local title = window.label
  -- tabs without a name of their own are labelled like "Window d7d1d090"
  if not title or title == "" or title:match("^Window %x+$") then
    local reply = rex.block.call(TERMINAL, "title", {
      session_id = session_id,
      block_id = anchor,
    })
    if reply and reply.title ~= "" then title = reply.title end
  end
  return title and title ~= "" and title or ("Tab " .. index)
end

-- Creates a throwaway window so a pane can be split into it and isolated for
-- transfer. Prefers viewer.file (no child process), falling back to a minimal
-- shell block on servers without the viewer creator.
local function placeholder_window(session_id)
  local tmp = rex.session.new_window({
    session_id = session_id,
    focus = false,
    layout = rex.layout.block({ flavor = "com.superlogical.viewer.file" }),
  })
  if tmp then return tmp end
  return check(rex.session.new_window({
    session_id = session_id,
    focus = false,
    layout = rex.layout.block({
      flavor = "com.superlogical.terminal.shell",
      options = { command = { "sleep", "60" }, shell = "none" },
    }),
  }))
end

-- Returns a window in `session_id` containing only `block_id`, isolating it
-- from a split or multi-layer tab via a throwaway window when needed.
local function isolate_pane(session_id, block_id)
  local at = locate(block_id, session_id)
  if #at.path == 0 and #at.window.layers == 1 then
    return at.window.window_id
  end
  local tmp = placeholder_window(session_id)
  local placeholder = tmp.block_ids[1]
  local moved, err = rex.session.move_block({
    session_id = session_id,
    block_id = block_id,
    anchor_block_id = placeholder,
  })
  rex.call("block.close", { session_id = session_id, block_id = placeholder })
  if moved == nil then error(err, 0) end
  return tmp.window_id
end

-- Rex's own pane.move_to_tab only lists tabs in the current session, and moving
-- to a new tab or another session are separate actions. This offers all of them
-- (across every session on the same server) in one searchable list.
rex.action({
  name = "move_pane_to_tab",
  title = "Move Pane to Tab or Session…",
  category = "Pane",
  run = function(ctx)
    local block_id = M.focused(ctx)
    local at = locate(block_id)
    local current_view = check(rex.session.view({}))
    local session_id = ctx.session_id or current_view.session_id
    local alone_in_tab = #at.path == 0 and #at.window.layers == 1
    local alone_in_session = alone_in_tab and #(current_view.windows or {}) == 1
    local items, targets = {}, {}

    -- a pane that is alone in its tab already has a tab of its own
    if not alone_in_tab then
      items[#items + 1] = { id = "new_tab", title = "New Tab", icon = "plus" }
    end
    for i, window in ipairs(current_view.windows or {}) do
      local anchor = tiled_anchor(window)
      if anchor and window.window_id ~= at.window.window_id then
        local id = "tab:" .. window.window_id
        targets[id] = {
          kind = "tab",
          session_id = session_id,
          window_id = window.window_id,
        }
        items[#items + 1] = {
          id = id,
          title = window_title(window, anchor, nil, i),
          subtitle = M.cwd(anchor),
          detail = "Tab " .. i,
          icon = "terminal",
        }
      end
    end

    if not alone_in_session then
      items[#items + 1] = {
        id = "new_session",
        title = "New Session",
        icon = "plus",
      }
    end

    local sessions = (rex.call("session.list") or {}).sessions or {}
    for _, session in ipairs(sessions) do
      if session.session_id ~= session_id then
        local view = rex.session.view({ session_id = session.session_id })
        if view then
          local label = session.label and session.label ~= "" and session.label
            or session.session_id
          local new_id = "new_tab:" .. session.session_id
          targets[new_id] = {
            kind = "new_tab",
            session_id = session.session_id,
          }
          items[#items + 1] = {
            id = new_id,
            title = "New Tab in " .. label,
            icon = "plus",
          }
          for i, window in ipairs(view.windows or {}) do
            local anchor = tiled_anchor(window)
            if anchor then
              local id = "tab:" .. window.window_id
              local cwd = M.cwd(anchor, session.session_id)
              targets[id] = {
                kind = "tab",
                session_id = session.session_id,
                window_id = window.window_id,
              }
              items[#items + 1] = {
                id = id,
                title = window_title(window, anchor, session.session_id, i),
                subtitle = cwd and (label .. " · " .. cwd) or label,
                detail = "Tab " .. i,
                icon = "terminal",
              }
            end
          end
        end
      end
    end

    if #items == 0 then return end

    local choice = rex.ui.pick({ title = "Move pane to", items = items })
    if not choice then return end

    if choice == "new_tab" then
      rex.client.queue("pane.move_to_new_tab")
      return
    end

    if choice == "new_session" then
      local src_window = isolate_pane(session_id, block_id)
      local created = check(rex.call("session.create", {}))
      local ok, err = rex.session.transfer_window({
        session_id = session_id,
        window_id = src_window,
        to_session_id = created.session_id,
        focus = true,
      })
      if ok == nil then
        rex.call("session.destroy", { session_id = created.session_id })
        error(err, 0)
      end
      select_in_app(ctx, created.session_id, nil, "session")
      return
    end

    local dest = targets[choice]
    local dest_view = check(rex.session.view({ session_id = dest.session_id }))
    if dest.kind == "new_tab" then
      local has_windows = #(dest_view.windows or {}) > 0
      local src_window = isolate_pane(session_id, block_id)
      check(rex.session.transfer_window({
        session_id = session_id,
        window_id = src_window,
        to_session_id = dest.session_id,
        focus = not has_windows or ctx.client_id == nil,
      }))
      if has_windows then
        select_in_app(ctx, dest.session_id, src_window, "window")
      elseif ctx.client_id then
        rex.client.queue("session.select", { session_id = dest.session_id })
      end
      return
    end

    local dest_window = find_window(dest_view, dest.window_id)
    local anchor = dest_window and tiled_anchor(dest_window)
    if not anchor then error("Target tab no longer exists", 0) end

    if dest.session_id == session_id then
      check(rex.session.move_block({
        block_id = block_id,
        anchor_block_id = anchor,
        direction = auto_direction(anchor),
      }))
      if ctx.client_id then
        rex.client.queue("session.select", {
          session_id = session_id,
          window_id = dest.window_id,
        })
      end
    else
      local src_window = isolate_pane(session_id, block_id)
      check(rex.session.transfer_window({
        session_id = session_id,
        window_id = src_window,
        to_session_id = dest.session_id,
        focus = false,
      }))
      check(rex.session.move_block({
        session_id = dest.session_id,
        block_id = block_id,
        anchor_block_id = anchor,
        direction = auto_direction(anchor, dest.session_id),
      }))
      check(rex.session.focus_block({
        session_id = dest.session_id,
        block_id = block_id,
      }))
      if ctx.client_id then
        rex.client.queue("session.select", {
          session_id = dest.session_id,
          window_id = dest.window_id,
        })
      end
    end
  end,
})

-- == Tabs and font ===========================================================

-- Like kitty, tabs start in the home directory and only splits keep the current
-- one. Rex's own client.tab.new starts in the focused pane's directory, and
-- Rex 1.0.1 has no setting for that (default_folder only covers new sessions).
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
    select_in_app(ctx, ctx.session_id, window.window_id, "window")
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
