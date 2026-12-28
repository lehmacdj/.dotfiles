-- Extract copyable/pasteable code and commands from Rex VT terminal captures.
--
-- Supports:
--   1. Invisible SGR underline-color tags: \e[58:2:1:2:N m ... \e[59m (N >= 4)
--      (N = 3 is reserved for zsh/prompt.zsh's RPROMPT and stripped.)
--   2. Literal backticks: `inline` and fenced ```...``` blocks.
--   3. Rendered Markdown inline code and fenced code blocks from claude, codex,
--      and agy, reconstructing TUI hard-wrapped lines using pane width.

local M = {}

local MAX_LINES = 300

local function utf8_len(s)
  local n = 0
  for i = 1, #s do
    local b = s:byte(i)
    if b < 0x80 or b >= 0xC0 then n = n + 1 end
  end
  return n
end

local function trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function rtrim(s)
  return (s:gsub("%s+$", ""))
end

local function fg_is_rgb(fg, r, g, b)
  return fg ~= nil and fg.kind == "rgb"
    and fg.r == r and fg.g == g and fg.b == b
end

local function fg_is_256(fg, n)
  return fg ~= nil and fg.kind == "256" and fg.n == n
end

local function bg_is_rgb(bg, r, g, b)
  return bg ~= nil and bg.kind == "rgb"
    and bg.r == r and bg.g == g and bg.b == b
end

-- Applies an SGR parameter string (inside \e[...m) to style `st`.
-- Handles both semicolon and colon subparameter forms (e.g. 58;2;1;2;4 and
-- 58:2:1:2:4 or 58:2::1:2:4).
local function apply_sgr(st, params)
  if params == "" then
    st.fg, st.bg, st.ul_tag = nil, nil, nil
    st.bold, st.dim, st.italic, st.underline = false, false, false, false
    return
  end

  local parts = {}
  for tok in (params .. ";"):gmatch("([^;]*);") do
    parts[#parts + 1] = tok
  end

  local i = 1
  while i <= #parts do
    local tok = parts[i]
    if tok:find(":", 1, true) then
      local sub = {}
      for s in (tok .. ":"):gmatch("([^:]*):") do
        sub[#sub + 1] = s
      end
      local head = tonumber(sub[1])
      local mode = tonumber(sub[2])
      if (head == 38 or head == 48 or head == 58) and mode == 2 then
        -- 58:2:r:g:b (5 parts) or 58:2:cs:r:g:b (6 parts)
        local off = #sub >= 6 and 4 or 3
        local r, g, b = tonumber(sub[off]), tonumber(sub[off + 1]), tonumber(sub[off + 2])
        if r and g and b then
          if head == 38 then
            st.fg = { kind = "rgb", r = r, g = g, b = b }
          elseif head == 48 then
            st.bg = { kind = "rgb", r = r, g = g, b = b }
          elseif r == 1 and g == 2 then
            st.ul_tag = b
          else
            st.ul_tag = nil
          end
        end
      elseif (head == 38 or head == 48) and mode == 5 then
        local n = tonumber(sub[3])
        if n then
          local c = { kind = "256", n = n }
          if head == 38 then st.fg = c else st.bg = c end
        end
      elseif head == 4 then
        st.underline = (tonumber(sub[2]) or 1) ~= 0
      end
      i = i + 1
    else
      local c = tonumber(tok) or 0
      if c == 0 then
        st.fg, st.bg, st.ul_tag = nil, nil, nil
        st.bold, st.dim, st.italic, st.underline = false, false, false, false
        i = i + 1
      elseif c == 1 then
        st.bold = true; i = i + 1
      elseif c == 2 then
        st.dim = true; i = i + 1
      elseif c == 3 then
        st.italic = true; i = i + 1
      elseif c == 4 then
        st.underline = true; i = i + 1
      elseif c == 22 then
        st.bold = false; st.dim = false; i = i + 1
      elseif c == 23 then
        st.italic = false; i = i + 1
      elseif c == 24 then
        st.underline = false; i = i + 1
      elseif c >= 30 and c <= 37 then
        st.fg = { kind = "256", n = c - 30 }; i = i + 1
      elseif c == 39 then
        st.fg = nil; i = i + 1
      elseif c >= 40 and c <= 47 then
        st.bg = { kind = "256", n = c - 40 }; i = i + 1
      elseif c == 49 then
        st.bg = nil; i = i + 1
      elseif c == 59 then
        st.ul_tag = nil; i = i + 1
      elseif c >= 90 and c <= 97 then
        st.fg = { kind = "256", n = c - 90 + 8 }; i = i + 1
      elseif c >= 100 and c <= 107 then
        st.bg = { kind = "256", n = c - 100 + 8 }; i = i + 1
      elseif c == 38 or c == 48 or c == 58 then
        local mode = tonumber(parts[i + 1])
        if mode == 5 and parts[i + 2] then
          local n = tonumber(parts[i + 2])
          if n then
            if c == 38 then st.fg = { kind = "256", n = n }
            elseif c == 48 then st.bg = { kind = "256", n = n }
            else st.ul_tag = nil end
          end
          i = i + 3
        elseif mode == 2 and parts[i + 4] then
          local r = tonumber(parts[i + 2])
          local g = tonumber(parts[i + 3])
          local b = tonumber(parts[i + 4])
          if r and g and b then
            if c == 38 then
              st.fg = { kind = "rgb", r = r, g = g, b = b }
            elseif c == 48 then
              st.bg = { kind = "rgb", r = r, g = g, b = b }
            elseif r == 1 and g == 2 then
              st.ul_tag = b
            else
              st.ul_tag = nil
            end
          end
          i = i + 5
        else
          i = i + 1
        end
      else
        i = i + 1
      end
    end
  end
end

-- Parses one VT line into styled runs and plain text.
-- Stops at zsh/prompt.zsh's RPROMPT marker (58:2:1:2:3) and treats CUF (\e[NC)
-- as unstyled default spaces so skipped cells never bleed into styled spans.
local function parse_vt_line(raw)
  local st = {
    fg = nil, bg = nil, ul_tag = nil,
    bold = false, dim = false, italic = false, underline = false, osc8 = false,
  }
  local runs = {}
  local pieces = {}
  local pos, len = 1, #raw

  local function push(text, style)
    if text == "" then return end
    pieces[#pieces + 1] = text
    runs[#runs + 1] = {
      text = text,
      fg = style.fg,
      bg = style.bg,
      bold = style.bold,
      dim = style.dim,
      italic = style.italic,
      underline = style.underline,
      osc8 = style.osc8,
      ul_tag = style.ul_tag,
    }
  end

  local plain_style = {
    fg = nil, bg = nil, ul_tag = nil,
    bold = false, dim = false, italic = false, underline = false, osc8 = false,
  }

  while pos <= len do
    local esc = raw:find("\27", pos, true)
    if not esc then
      push(raw:sub(pos), st)
      break
    end
    if esc > pos then
      push(raw:sub(pos, esc - 1), st)
    end
    local next_ch = raw:sub(esc + 1, esc + 1)
    if next_ch == "[" then
      local s, e, params, final = raw:find("^%[([0-9;:?]*)([%a@`])", esc + 1)
      if s then
        if final == "m" then
          apply_sgr(st, params)
          -- RPROMPT marker (zsh/prompt.zsh): discard the rest of the line
          if st.ul_tag == 3 then break end
        elseif final == "C" then
          local n = tonumber(params) or 1
          push(string.rep(" ", n), plain_style)
        end
        pos = e + 1
      else
        pos = esc + 2
      end
    elseif next_ch == "]" then
      -- OSC terminated by BEL (\7) or ST (\27\\)
      local bel = raw:find("\7", esc + 2, true)
      local st_end = raw:find("\27\\", esc + 2, true)
      local body_end, after
      if bel and (not st_end or bel < st_end) then
        body_end, after = bel - 1, bel + 1
      elseif st_end then
        body_end, after = st_end - 1, st_end + 2
      else
        break
      end
      local body = raw:sub(esc + 2, body_end)
      if body:sub(1, 2) == "8;" then
        local url = body:match("^8;[^;]*;(.*)$")
        st.osc8 = (url ~= nil and url ~= "")
      end
      pos = after
    else
      pos = esc + 2
    end
  end

  local text = table.concat(pieces)
  local trimmed = rtrim(text)
  local indent = nil
  if trimmed ~= "" then
    indent = #(trimmed:match("^( *)") or "")
  end

  return {
    text = text,
    rtrim = trimmed,
    indent = indent,
    col_end = utf8_len(trimmed),
    runs = runs,
  }
end

local function split_lines(vt_text)
  local raw_lines = {}
  for line in (vt_text .. "\n"):gmatch("(.-)\r?\n") do
    raw_lines[#raw_lines + 1] = line
  end
  local start = math.max(1, #raw_lines - MAX_LINES + 1)
  local lines = {}
  for i = start, #raw_lines do
    lines[#lines + 1] = parse_vt_line(raw_lines[i])
  end
  return lines
end

-- Dedents a list of raw text lines by their minimum common leading whitespace.
local function dedent(raw_lines)
  local min_indent = nil
  for _, s in ipairs(raw_lines) do
    local t = rtrim(s)
    if t ~= "" then
      local ind = #(t:match("^( *)") or "")
      if not min_indent or ind < min_indent then min_indent = ind end
    end
  end
  min_indent = min_indent or 0
  local out = {}
  for _, s in ipairs(raw_lines) do
    local t = rtrim(s)
    if t == "" then
      out[#out + 1] = ""
    else
      out[#out + 1] = t:sub(min_indent + 1)
    end
  end
  -- Trim leading/trailing blank lines
  while #out > 0 and out[1] == "" do table.remove(out, 1) end
  while #out > 0 and out[#out] == "" do out[#out] = nil end
  return table.concat(out, "\n")
end

-- Reconstructs TUI hard-wrapped code lines into logical lines, then dedents.
local function assemble_code_block(block_lines, columns, agent)
  local base_indent = nil
  for _, l in ipairs(block_lines) do
    if l.indent and (not base_indent or l.indent < base_indent) then
      base_indent = l.indent
    end
  end
  base_indent = base_indent or 0

  local right_margin = agent == "agy" and 2 or 0
  local logical = {}

  for _, l in ipairs(block_lines) do
    local stripped = l.rtrim:sub(base_indent + 1)
    local prev = logical[#logical]
    local joined = false
    if prev and columns and columns > 0 and l.indent == base_indent
      and stripped ~= "" and not prev.text:match("\\%s*$")
    then
      local first_word = stripped:match("^%S+") or ""
      local threshold = columns - math.max(right_margin, 2)
      if prev.col_end + 1 + utf8_len(first_word) > threshold then
        -- Unbroken single token spanning the full width: join without space
        local sep = (not prev.text:find("%s") and prev.col_end >= threshold)
          and "" or " "
        prev.text = prev.text .. sep .. stripped
        prev.col_end = l.col_end
        joined = true
      end
    end
    if not joined then
      logical[#logical + 1] = {
        text = l.rtrim == "" and "" or l.rtrim:sub(base_indent + 1),
        col_end = l.col_end,
      }
    end
  end

  local out = {}
  for _, entry in ipairs(logical) do
    out[#out + 1] = entry.text
  end
  while #out > 0 and out[1] == "" do table.remove(out, 1) end
  while #out > 0 and out[#out] == "" do out[#out] = nil end
  return table.concat(out, "\n")
end

-- == Agent Detection =========================================================

local function normalize_agent(name)
  if not name or name == "" then return nil end
  local lower = name:lower()
  if lower == "claude" or lower:find("^claude[%s%-]") then return "claude" end
  if lower == "codex" or lower:find("^codex[%s%-]") then return "codex" end
  if lower == "agy" or lower == "antigravity" then return "agy" end
  return nil
end

local function is_hrule(s)
  return #s >= 60 and s:gsub("─", "") == ""
end

-- Falls back to recognizing TUI chrome on screen so extraction works even
-- inside `ssh` or `tmux` where `process.foreground.name` isn't the LLM.
local function detect_agent(lines, explicit)
  local from_proc = normalize_agent(explicit)
  if from_proc then return from_proc end

  local start = math.max(1, #lines - 40)
  for i = #lines, start, -1 do
    local l = lines[i]
    local t = l.rtrim
    if t:find("Antigravity CLI", 1, true)
      or t:find("Auto mode: edits & safe commands", 1, true)
    then
      return "agy"
    end
    if t:find("Ask Codex to do anything", 1, true) then
      return "codex"
    end
    for _, r in ipairs(l.runs) do
      if bg_is_rgb(r.bg, 65, 69, 76) and t:find("›", 1, true) then
        return "codex"
      end
    end
    if t:find("^❯") or t:find("^⏺ ") or t:find("^✻ ") then
      return "claude"
    end
  end
  return nil
end

-- == Extractor 1: Invisible SGR Tags (58:2:1:2:4..255) =======================

-- Returns a list of { line = idx, text = str, kind = "block"|"inline" }.
local function extract_sgr_tagged(lines)
  local results = {}
  local cur_id, cur_lines, cur_end = nil, nil, nil

  local function flush()
    if cur_lines and #cur_lines > 0 then
      local text = dedent(cur_lines)
      if text ~= "" then
        results[#results + 1] = { line = cur_end, text = text, kind = "block" }
      end
    end
    cur_id, cur_lines, cur_end = nil, nil, nil
  end

  for idx, l in ipairs(lines) do
    local tag_id = nil
    local has_tagged = false
    local has_untagged_text = false
    local multi_ids = false

    for _, r in ipairs(l.runs) do
      local non_ws = r.text:find("%S") ~= nil
      if r.ul_tag and r.ul_tag >= 4 then
        if non_ws then
          has_tagged = true
          if tag_id and tag_id ~= r.ul_tag then multi_ids = true end
          tag_id = r.ul_tag
        elseif not tag_id then
          tag_id = r.ul_tag
        end
      elseif non_ws then
        has_untagged_text = true
      end
    end

    -- Full-line tagged (or tagged blank line continuing an open block)
    if (has_tagged and not has_untagged_text and not multi_ids)
      or (not has_tagged and not has_untagged_text and cur_id and tag_id == cur_id)
    then
      if cur_id == tag_id then
        cur_lines[#cur_lines + 1] = l.rtrim
        cur_end = idx
      else
        flush()
        if has_tagged then
          cur_id = tag_id
          cur_lines = { l.rtrim }
          cur_end = idx
        end
      end
    else
      flush()
      if has_tagged then
        -- Inline tagged span(s) on this line
        local span_id, buf = nil, {}
        local function flush_inline()
          if #buf > 0 then
            local text = trim(table.concat(buf))
            if text ~= "" then
              results[#results + 1] = { line = idx, text = text, kind = "inline" }
            end
          end
          span_id, buf = nil, {}
        end
        for _, r in ipairs(l.runs) do
          if r.ul_tag and r.ul_tag >= 4 then
            if span_id and span_id ~= r.ul_tag then flush_inline() end
            span_id = r.ul_tag
            buf[#buf + 1] = r.text
          else
            flush_inline()
          end
        end
        flush_inline()
      end
    end
  end
  flush()
  return results
end

-- == Extractor 2: Literal Backticks ==========================================

local function extract_backticks(lines, body_end)
  local results = {}
  local i = 1
  local limit = body_end or #lines

  while i <= limit do
    local t = lines[i].rtrim
    local fence = t:match("^%s*(```+)%s*[%w_.+-]*%s*$")
    if fence then
      local body = {}
      local j = i + 1
      local closed = false
      while j <= limit do
        local close = lines[j].rtrim:match("^%s*(```+)%s*$")
        if close and #close >= #fence then
          closed = true
          break
        end
        body[#body + 1] = lines[j].rtrim
        j = j + 1
      end
      if closed then
        local text = dedent(body)
        if text ~= "" then
          results[#results + 1] = { line = j, text = text, kind = "block" }
        end
        i = j + 1
      else
        i = i + 1
      end
    else
      for match in t:gmatch("`+([^`]+)`+") do
        local text = trim(match)
        if text ~= "" then
          results[#results + 1] = { line = i, text = text, kind = "inline" }
        end
      end
      i = i + 1
    end
  end
  return results
end

-- == Extractor 3: Rendered LLM Output (claude / codex / agy) =================

local function line_has_bg_rgb(l, r, g, b)
  for _, run in ipairs(l.runs) do
    if bg_is_rgb(run.bg, r, g, b) then return true end
  end
  return false
end

-- Finds the last line of conversation body above the TUI input/status footer.
local function find_body_end(lines, agent)
  if agent == "claude" then
    for i = #lines, 1, -1 do
      if lines[i].rtrim:find("^❯") then
        if i > 1 and is_hrule(lines[i - 1].rtrim) then return i - 2 end
        return i - 1
      end
    end
  elseif agent == "codex" then
    for i = #lines, 1, -1 do
      if line_has_bg_rgb(lines[i], 65, 69, 76) then
        local top = i
        while top > 1 and line_has_bg_rgb(lines[top - 1], 65, 69, 76) do
          top = top - 1
        end
        return top - 1
      end
    end
  elseif agent == "agy" then
    for i = #lines, 1, -1 do
      local t = lines[i].rtrim
      if t:find("^>") and i > 1 and is_hrule(lines[i - 1].rtrim) then
        return i - 2
      end
    end
  end
  return #lines
end

local function is_claude_user_or_chrome(l)
  if line_has_bg_rgb(l, 50, 50, 50) then return true end
  local t = l.rtrim
  if t == "" then return false end
  if is_hrule(t) then return true end
  if t:find("^%s*✻ ") or t:find("^%s*Thought for ") then return true end
  -- Warning banner (amber RGB 255,193,7)
  local all_amber = true
  for _, r in ipairs(l.runs) do
    if r.text:find("%S") and not fg_is_rgb(r.fg, 255, 193, 7) then
      all_amber = false; break
    end
  end
  return all_amber
end

local function is_claude_prose_prefix(t)
  return t:find("^⏺") ~= nil
    or t:find("^%s*▎") ~= nil
    or t:find("^%s*[%-*] ") ~= nil
    or t:find("^%s*• ") ~= nil
    or t:find("^%s*%d+%. ") ~= nil
end

-- Returns "untagged", "highlighted", "plain_indented", or nil.
local function classify_claude_line(l)
  if l.rtrim == "" or is_claude_user_or_chrome(l) then return nil end
  if not l.indent or l.indent < 2 then return nil end
  if is_claude_prose_prefix(l.rtrim) then return nil end

  local has_non_ws = false
  local all_periwinkle = true
  local has_syntax_256 = false
  local has_prose_style = false

  for _, r in ipairs(l.runs) do
    if r.text:find("%S") then
      has_non_ws = true
      if not fg_is_rgb(r.fg, 177, 185, 249) or r.italic then
        all_periwinkle = false
      end
      if r.fg and r.fg.kind == "256" and not r.osc8 then
        has_syntax_256 = true
      end
      if r.bold or r.italic or r.osc8 or r.dim then
        has_prose_style = true
      end
    end
  end

  if not has_non_ws then return nil end
  if all_periwinkle then return "untagged" end
  if has_syntax_256 then return "highlighted" end
  if not has_prose_style then return "plain_indented" end
  return nil
end

local function extract_claude(lines, body_end, columns)
  local results = {}
  local is_code = {}

  -- Pass 1: identify code-block lines (untagged periwinkle blocks, plus
  -- contiguous non-blank paragraphs containing syntax-highlighted lines).
  local i = 1
  while i <= body_end do
    local cls = classify_claude_line(lines[i])
    if cls == "untagged" then
      local j = i
      while j <= body_end and classify_claude_line(lines[j]) == "untagged" do
        is_code[j] = true
        j = j + 1
      end
      local block = {}
      for k = i, j - 1 do block[#block + 1] = lines[k] end
      local text = assemble_code_block(block, columns, "claude")
      if text ~= "" then
        results[#results + 1] = { line = j - 1, text = text, kind = "block" }
      end
      i = j
    elseif cls == "highlighted" or cls == "plain_indented" then
      local j = i
      local has_hl = false
      while j <= body_end do
        local c = classify_claude_line(lines[j])
        if c == "highlighted" then
          has_hl = true
          j = j + 1
        elseif c == "plain_indented" then
          j = j + 1
        else
          break
        end
      end
      if has_hl then
        local block = {}
        for k = i, j - 1 do
          is_code[k] = true
          block[#block + 1] = lines[k]
        end
        local text = assemble_code_block(block, columns, "claude")
        if text ~= "" then
          results[#results + 1] = { line = j - 1, text = text, kind = "block" }
        end
      end
      i = j
    else
      i = i + 1
    end
  end

  -- Pass 2: inline code spans (periwinkle RGB 177,185,249) on non-code lines.
  for idx = 1, body_end do
    local l = lines[idx]
    if not is_code[idx] and not is_claude_user_or_chrome(l) then
      local buf = {}
      local function flush_inline()
        if #buf > 0 then
          local text = trim(table.concat(buf))
          if text ~= "" then
            results[#results + 1] = { line = idx, text = text, kind = "inline" }
          end
          buf = {}
        end
      end
      for _, r in ipairs(l.runs) do
        if fg_is_rgb(r.fg, 177, 185, 249) and not r.osc8 then
          buf[#buf + 1] = r.text
        else
          flush_inline()
        end
      end
      flush_inline()
    end
  end

  return results
end

local function is_codex_user_or_chrome(l)
  if line_has_bg_rgb(l, 74, 77, 84) or line_has_bg_rgb(l, 65, 69, 76) then
    return true
  end
  if l.rtrim:find("^%s*Worked for ") then return true end
  return false
end

local function is_codex_code_line(l)
  if l.rtrim == "" or is_codex_user_or_chrome(l) then return false end
  if not l.indent or l.indent < 2 then return false end
  -- Exclude headings (bold), blockquotes (> in pink 245,194,231), and bullets
  local trimmed = l.rtrim:sub(l.indent + 1)
  if trimmed:find("^• ") or trimmed:find("^> ") then return false end

  local has_non_ws = false
  for _, r in ipairs(l.runs) do
    if r.text:find("%S") then
      has_non_ws = true
      if not r.fg or r.fg.kind ~= "rgb" then return false end
      if r.bold or r.underline or r.osc8 then return false end
      if fg_is_rgb(r.fg, 245, 194, 231) then return false end
    end
  end
  return has_non_ws
end

local function extract_codex(lines, body_end, columns)
  local results = {}
  local is_code = {}

  -- Pass 1: fenced syntax-highlighted code blocks (every token has RGB fg).
  local i = 1
  while i <= body_end do
    if is_codex_code_line(lines[i]) then
      local j = i
      local block = {}
      while j <= body_end and is_codex_code_line(lines[j]) do
        is_code[j] = true
        block[#block + 1] = lines[j]
        j = j + 1
      end
      local text = assemble_code_block(block, columns, "codex")
      if text ~= "" then
        results[#results + 1] = { line = j - 1, text = text, kind = "block" }
      end
      i = j
    else
      i = i + 1
    end
  end

  -- Pass 2: inline code (Catppuccin green 166,227,161) on non-code lines.
  for idx = 1, body_end do
    local l = lines[idx]
    if not is_code[idx] and not is_codex_user_or_chrome(l) then
      local buf = {}
      local function flush_inline()
        if #buf > 0 then
          local text = trim(table.concat(buf))
          if text ~= "" then
            results[#results + 1] = { line = idx, text = text, kind = "inline" }
          end
          buf = {}
        end
      end
      for _, r in ipairs(l.runs) do
        if fg_is_rgb(r.fg, 166, 227, 161) and not r.osc8 then
          buf[#buf + 1] = r.text
        else
          flush_inline()
        end
      end
      flush_inline()
    end
  end

  return results
end

local function is_agy_user_line(l)
  if l.rtrim == "" then return false end
  local has_non_ws = false
  for _, r in ipairs(l.runs) do
    if r.text:find("%S") then
      has_non_ws = true
      if not (r.bold and fg_is_256(r.fg, 4)) then return false end
    end
  end
  return has_non_ws
end

local function is_agy_code_line(l)
  if l.rtrim == "" or is_agy_user_line(l) then return false end
  if not l.indent or l.indent < 4 then return false end
  -- Exclude the Antigravity CLI banner (which uses RGB block chars)
  local has_non_ws = false
  for _, r in ipairs(l.runs) do
    if r.text:find("%S") then
      has_non_ws = true
      if not r.fg or r.fg.kind ~= "256" or r.fg.n < 16 then return false end
    end
  end
  return has_non_ws
end

local function extract_agy(lines, body_end, columns)
  local results = {}
  local is_code = {}

  -- Pass 1: fenced code blocks (indent >= 4, every token uses 256-color >= 16).
  local i = 1
  while i <= body_end do
    if is_agy_code_line(lines[i]) then
      local j = i
      local block = {}
      while j <= body_end and is_agy_code_line(lines[j]) do
        is_code[j] = true
        block[#block + 1] = lines[j]
        j = j + 1
      end
      local text = assemble_code_block(block, columns, "agy")
      if text ~= "" then
        results[#results + 1] = { line = j - 1, text = text, kind = "block" }
      end
      i = j
    else
      i = i + 1
    end
  end

  -- Pass 2: inline code (bright blue 38;5;12, non-bold, non-OSC8).
  -- Assistant lines in agy are always indented >= 2 spaces; requiring that
  -- skips column-0 UI elements like the shimmer spinner animation.
  for idx = 1, body_end do
    local l = lines[idx]
    if not is_code[idx] and not is_agy_user_line(l)
      and l.indent and l.indent >= 2
      and not l.rtrim:find("Antigravity CLI", 1, true)
    then
      local buf = {}
      local function flush_inline()
        if #buf > 0 then
          local text = trim(table.concat(buf))
          if text ~= "" then
            results[#results + 1] = { line = idx, text = text, kind = "inline" }
          end
          buf = {}
        end
      end
      for _, r in ipairs(l.runs) do
        if fg_is_256(r.fg, 12) and not r.bold and not r.osc8 then
          buf[#buf + 1] = r.text
        else
          flush_inline()
        end
      end
      flush_inline()
    end
  end

  return results
end

-- == Public API ==============================================================

-- Extracts code/command snippets from a Rex VT capture, newest first.
-- opts: { agent = "claude"|"codex"|"agy"|nil, columns = integer|nil }
-- Returns a list of { text = string, kind = "block"|"inline" }.
function M.extract(vt_text, opts)
  opts = opts or {}
  local lines = split_lines(vt_text or "")
  local agent = detect_agent(lines, opts.agent)
  local body_end = agent and find_body_end(lines, agent) or #lines

  -- Collect from all applicable extractors with line numbers so we can sort
  -- newest-first and deduplicate cleanly.
  local raw = {}
  local seq = 0
  local function add_all(items, priority)
    for _, item in ipairs(items) do
      seq = seq + 1
      raw[#raw + 1] = {
        line = item.line,
        seq = seq,
        priority = priority,
        text = item.text,
        kind = item.kind,
      }
    end
  end

  add_all(extract_sgr_tagged(lines), 1)
  if agent == "claude" then
    add_all(extract_claude(lines, body_end, opts.columns), 2)
  elseif agent == "codex" then
    add_all(extract_codex(lines, body_end, opts.columns), 2)
  elseif agent == "agy" then
    add_all(extract_agy(lines, body_end, opts.columns), 2)
  end
  -- Always also pick up literal backticks (e.g. raw markdown, shell output).
  -- In agy, skip the blue user-prompt echo so raw markdown in prompts doesn't
  -- duplicate the rendered assistant output above/below it.
  if agent == "agy" then
    local non_user = {}
    for idx = 1, body_end do
      non_user[idx] = is_agy_user_line(lines[idx]) and { rtrim = "" } or lines[idx]
    end
    add_all(extract_backticks(non_user, body_end), 3)
  else
    add_all(extract_backticks(lines, body_end), 3)
  end

  -- Sort newest first (higher line number first; on the same line, preserve
  -- extractor priority then left-to-right order).
  table.sort(raw, function(a, b)
    if a.line ~= b.line then return a.line > b.line end
    if a.priority ~= b.priority then return a.priority < b.priority end
    return a.seq < b.seq
  end)

  local out, seen = {}, {}
  for _, item in ipairs(raw) do
    if not seen[item.text] then
      seen[item.text] = true
      out[#out + 1] = { text = item.text, kind = item.kind }
    end
  end
  return out
end

M._parse_vt_line = parse_vt_line
M._detect_agent = detect_agent
M._dedent = dedent

return M
