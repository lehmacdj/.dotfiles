-- cmd+h/j/k/l move between panes, and between nvim's splits when it's focused.
--
-- nvim announces itself with a status record (see
-- nvim.symconfig/plugin/split-navigation.lua). Then the key goes to nvim, which
-- moves to the next pane with `rex focus` once it's at its edge.

local TERMINAL = "com.superlogical.terminal"

local function nvim_handles_keys(block_id)
  local reply = block_id and rex.block.call(TERMINAL, "program_status", { block_id = block_id })
  for _, record in ipairs(reply and reply.records or {}) do
    if record.id == "nvim" then return true end
  end
  return false
end

for key, direction in pairs({ h = "left", j = "down", k = "up", l = "right" }) do
  rex.bind("cmd+" .. key, function(ctx)
    -- a key that no function handles is sent to the terminal
    if nvim_handles_keys(ctx.block_id) then return false end
    rex.session.focus_direction({ direction = direction, wrap = false })
    return true
  end)
end
