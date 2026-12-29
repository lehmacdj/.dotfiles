#!/usr/bin/env luajit
-- Unit tests for rex.symconfig/code_hints.lua.
-- Run with: luajit rex.symconfig/test_code_hints.lua

local dir = debug.getinfo(1, "S").source:match("^@(.+)/[^/]+$") or "."
package.path = dir .. "/?.lua;" .. package.path

local ch = require("code_hints")

local passed, failed = 0, 0

local function eq_list(actual, expected)
  if #actual ~= #expected then return false end
  for i = 1, #expected do
    if actual[i].text ~= expected[i] then return false end
  end
  return true
end

local function format_texts(items)
  local out = {}
  for i, it in ipairs(items) do
    out[i] = string.format("  [%d] %q", i, it.text)
  end
  return table.concat(out, "\n")
end

local function test(name, fn)
  local ok, err = pcall(fn)
  if ok then
    passed = passed + 1
  else
    failed = failed + 1
    io.stderr:write("FAIL: " .. name .. "\n" .. tostring(err) .. "\n\n")
  end
end

local function assert_texts(actual, expected)
  if not eq_list(actual, expected) then
    local exp_fmt = {}
    for i, s in ipairs(expected) do
      exp_fmt[i] = string.format("  [%d] %q", i, s)
    end
    error(
      "Expected:\n" .. table.concat(exp_fmt, "\n")
        .. "\nActual:\n" .. format_texts(actual),
      2
    )
  end
end

-- == 1. Literal backticks ====================================================

test("literal inline backticks and dedup newest first", function()
  local vt = table.concat({
    "Run `git status` first",
    "Then `jj diff` or `git status` again",
  }, "\n")
  assert_texts(ch.extract(vt), { "jj diff", "git status" })
end)

test("literal multi-line fenced code block with dedent", function()
  local vt = table.concat({
    "Try this:",
    "  ```bash",
    "  for f in *.lua; do",
    "    echo \"$f\"",
    "  done",
    "  ```",
    "Done.",
  }, "\n")
  assert_texts(ch.extract(vt), {
    "for f in *.lua; do\n  echo \"$f\"\ndone",
  })
end)

test("unclosed backtick fence does not eat subsequent inline backticks", function()
  local vt = table.concat({
    "```bash",
    "Run `echo ok` instead",
  }, "\n")
  assert_texts(ch.extract(vt), { "echo ok" })
end)

-- == 2. Invisible SGR underline-color tags ===================================

test("invisible SGR inline tags (colon, semicolon, colorspace) and RPROMPT strip", function()
  local vt = table.concat({
    -- RPROMPT tag 58;2;1;2;3 should be stripped, not extracted; it also starts
    -- a command section, so items from this command are ordered top-to-bottom.
    "\27[32m❯\27[0m ls\27[20C\27[58;2;1;2;3m~/repo main\27[0m",
    "Run \27[58:2:1:2:4mrex config reload\27[59m now",
    "Or \27[1;32;58;2;1;2;4mjj tug\27[0m and \27[58:2::1:2:4mjj status\27[59m",
  }, "\n")
  assert_texts(ch.extract(vt), {
    "rex config reload",
    "jj tug",
    "jj status",
  })
end)

test("invisible SGR multi-line blocks and adjacent distinct IDs", function()
  local vt = table.concat({
    "  \27[58:2:1:2:4mfor x in a b; do\27[59m",
    "  \27[58:2:1:2:4m  echo $x\27[59m",
    "  \27[58:2:1:2:4mdone\27[59m",
    "  \27[58:2:1:2:5mgit status\27[59m",
    "  \27[58:2:1:2:5mgit diff\27[59m",
  }, "\n")
  assert_texts(ch.extract(vt), {
    "git status\ngit diff",
    "for x in a b; do\n  echo $x\ndone",
  })
end)

-- == 3. Claude Code VT rendering =============================================

test("claude fenced blocks (untagged, highlighted, wrapped) skip inline code and chrome", function()
  local vt = table.concat({
    -- User prompt bubble (bg 50,50,50) should be ignored
    "\27[0m\27[48;2;50;50;50m  \27[38;5;6mecho\27[48;2;50;50;50m ignored\27[0m",
    "",
    "\27[2C\27[0m\27[38;2;168;168;168mThought for \27[1m\27[38;2;168;168;168m3s\27[0m",
    "\27[0m\27[38;2;255;255;255m⏺\27[1C\27[0m\27[1mRunning the tests\27[0m",
    "",
    "\27[2CRun\27[1C\27[0m\27[1mthis\27[1C\27[0mcheck\27[1C\27[0m\27[38;5;12m\27]8;id=1;https://example.com\27\\Rex docs\27[0m\27]8;;\27\\:",
    "",
    "\27[2C-\27[1CFirst\27[1Ccheck\27[1C\27[0m\27[38;2;177;185;249mjj status\27[1C\27[0min\27[1Crepo",
    "",
    "\27[2C\27[0m\27[2m▎\27[1C\27[0m\27[3mNote: pipe to \27[0m\27[3m\27[38;2;177;185;249mpbcopy\27[0m",
    "",
    -- Wrapped 80-col shell command
    "\27[2Cfind\27[1C/Users/devin/.dotfiles\27[1C-maxdepth\27[1C3\27[1C-\27[0m\27[38;5;6mtype\27[1C\27[0mf\27[1C-name\27[1C\27[0m\27[38;5;1m'*.lua'\27[1C\27[0m-\27[0m\27[38;5;6mexec\27[1C\27[0mgrep\27[1C-Hn",
    "  \27[0m\27[38;5;1m'rex.action'\27[0m {} + | \27[0m\27[38;5;6msort\27[0m -u ",
    "",
    -- Multi-line block with unhighlighted curl line in the middle
    "\27[2C\27[0m\27[38;5;12mfor\27[1C\27[0mf\27[1C\27[0m\27[38;5;12min\27[1C\27[0m*.lua;\27[1C\27[0m\27[38;5;12mdo\27[0m",
    "    \27[0m\27[38;5;6mecho\27[0m \27[0m\27[38;5;1m\"checking \27[0m$f\"",
    "  \27[0m\27[38;5;12mdone\27[0m",
    "  curl\27[1C-sS\27[1Chttps://example.com/api\27[1C\\",
    "    -H \27[0m\27[38;5;1m\"Authorization: Bearer token\"\27[1C\27[0m\\",
    "    | jq \27[0m\27[38;5;1m'.items[]'\27[0m",
    "",
    -- Untagged fenced block (periwinkle)
    "\27[2C\27[0m\27[38;2;177;185;249mgit diff --stat\27[0m",
    "",
    "\27[0m\27[38;2;168;168;168m✻\27[1CWorked for 3s\27[0m",
    "\27[0m\27[38;2;136;136;136m" .. string.rep("─", 80) .. "\27[0m",
    "❯ ",
    "\27[0m\27[38;2;136;136;136m" .. string.rep("─", 80) .. "\27[0m",
    "  \27[38;5;4m~/\27[38;5;5m.dotfiles\27[0m",
  }, "\n")

  local expected = {
    "find /Users/devin/.dotfiles -maxdepth 3 -type f -name '*.lua' -exec grep -Hn 'rex.action' {} + | sort -u",
    "for f in *.lua; do\n  echo \"checking $f\"\ndone\ncurl -sS https://example.com/api \\\n  -H \"Authorization: Bearer token\" \\\n  | jq '.items[]'",
    "git diff --stat",
  }
  assert_texts(ch.extract(vt, { agent = "claude", columns = 80 }), expected)
  -- Also works via screen-chrome auto-detection (e.g. over ssh)
  assert_texts(ch.extract(vt, { agent = "ssh", columns = 80 }), expected)
end)

-- == 4. Codex VT rendering ===================================================

test("codex fenced blocks skip inline code and chrome", function()
  local vt = table.concat({
    -- User prompt bubble (bg 74,77,84) should be ignored
    "\27[0m\27[48;2;74;77;84m  \27[38;2;137;180;250mecho\27[48;2;74;77;84m ignored\27[0m",
    " ",
    "\27[0m\27[2m• \27[0m\27[1m\27[38;2;250;179;135m## Running the tests\27[0m",
    " ",
    "  Run \27[0m\27[1m\27[38;2;243;139;168mthis\27[0m \27[0m\27[3m\27[38;2;243;139;168mcommand\27[0m or check\27[1C\27[0m\27[4m\27[38;2;137;180;250m\27]8;;https://example.com\27\\Rex docs\27[0m\27]8;;\27\\:",
    " ",
    "  \27[0m\27[38;2;148;226;213m• \27[0mFirst check \27[0m\27[38;2;166;227;161mjj status\27[0m in your repo",
    " ",
    "\27[0m\27[38;2;245;194;231m  > Note: you can also pipe to \27[0m\27[38;2;166;227;161mpbcopy\27[0m",
    " ",
    -- Wrapped 80-col command whose continuation line is pure green string literal
    "  \27[0m\27[38;2;137;180;250mecho\27[0m\27[38;2;205;214;244m \27[0m\27[38;2;166;227;161m\"one\"\27[0m\27[38;2;205;214;244m \27[0m\27[38;2;148;226;213m&&\27[0m\27[38;2;205;214;244m \27[0m\27[38;2;137;180;250mecho\27[0m\27[38;2;205;214;244m \27[0m\27[38;2;166;227;161m\"two\"\27[0m\27[38;2;205;214;244m \27[0m\27[38;2;148;226;213m&&\27[0m\27[38;2;205;214;244m \27[0m\27[38;2;137;180;250mecho\27[0m\27[38;2;205;214;244m \27[0m\27[38;2;166;227;161m\"three\"\27[0m\27[38;2;205;214;244m \27[0m\27[38;2;148;226;213m&&\27[0m\27[38;2;205;214;244m \27[0m\27[38;2;137;180;250mecho\27[0m\27[38;2;205;214;244m \27[0m\27[38;2;166;227;161m\"four\"\27[0m\27[38;2;205;214;244m \27[0m\27[38;2;148;226;213m&&\27[0m\27[38;2;205;214;244m \27[0m\27[38;2;137;180;250mecho\27[0m\27[38;2;205;214;244m \27[0m\27[38;2;166;227;161m\"five\"\27[0m\27[38;2;205;214;244m \27[0m\27[38;2;148;226;213m&&\27[0m\27[38;2;205;214;244m \27[0m\27[38;2;137;180;250mecho\27[0m",
    " \27[1C\27[0m\27[38;2;166;227;161m\"six\"\27[0m",
    " ",
    "\27[0m\27[2m  Worked for 6s • 21:48\27[0m",
    "\27[0m\27[1m\27[38;2;255;255;255m\27[48;2;65;69;76m› Ask Codex to do anything\27[0m",
  }, "\n")

  local expected = {
    "echo \"one\" && echo \"two\" && echo \"three\" && echo \"four\" && echo \"five\" && echo \"six\"",
  }
  assert_texts(ch.extract(vt, { agent = "codex", columns = 80 }), expected)
  assert_texts(ch.extract(vt, { agent = nil, columns = 80 }), expected)
end)

-- == 5. Agy VT rendering =====================================================

test("agy fenced blocks (tagged, untagged, wrapped, OSC8) skip inline code and chrome", function()
  local vt = table.concat({
    "\27[0m\27[1m\27[38;5;4m> user prompt with `ignored_backtick`\27[0m",
    "",
    "  • First check \27[0m\27[38;5;12mjj status\27[0m in your repo",
    "  │ Note: pipe to \27[0m\27[38;5;12mpbcopy\27[0m",
    "",
    -- Wrapped at col 76 (agy right margin)
    "    \27[0m\27[38;5;252mfind /Users/devin/.dotfiles -maxdepth \27[0m\27[38;5;67m3\27[0m\27[38;5;252m -type f -name \27[0m\27[38;5;214m'*.lua'\27[0m\27[38;5;252m -exec grep\27[0m",
    "    \27[0m\27[38;5;252m-Hn \27[0m\27[38;5;214m'rex.action'\27[0m\27[38;5;252m {} + | sort -u\27[0m",
    "",
    -- Code block containing an OSC 8 link
    "    \27[0m\27[38;5;252mcurl -sS \27]8;id=1;https://example.com/api\27\\https://example.com/api\27]8;;\27\\ \27[0m\27[38;5;214m\\\27[0m",
    "    \27[0m\27[38;5;252m  | jq \27[0m\27[38;5;214m'.items[]'\27[0m",
    "",
    -- Untagged fenced block (38;5;252)
    "    \27[0m\27[38;5;252mgit diff --stat\27[0m",
    "",
    -- Column-0 shimmer spinner must NOT be picked up as inline code
    "⠧ \27[0m\27[38;5;12mRu\27[0m\27[38;5;8mnning command... 5s\27[0m",
    "\27[0m\27[38;5;8m" .. string.rep("─", 80) .. "\27[0m",
    "\27[0m\27[38;5;12m>\27[0m \27[0m\27[38;5;8mAuto mode: edits & safe commands auto-approved\27[0m",
    "\27[0m\27[38;5;8m" .. string.rep("─", 80) .. "\27[0m",
  }, "\n")

  local expected = {
    "find /Users/devin/.dotfiles -maxdepth 3 -type f -name '*.lua' -exec grep -Hn 'rex.action' {} + | sort -u",
    "curl -sS https://example.com/api \\\n  | jq '.items[]'",
    "git diff --stat",
  }
  assert_texts(ch.extract(vt, { agent = "agy", columns = 80 }), expected)
  assert_texts(ch.extract(vt, { agent = "ssh", columns = 80 }), expected)
end)

-- == 6. Unbroken long token wrap =============================================

test("unbroken long URL wrapped across 80 cols joins without space", function()
  local part1 = string.rep("a", 74)
  local part2 = "bbbbbbbb"
  local vt = table.concat({
    "    \27[38;5;252m" .. part1 .. "\27[0m",
    "    \27[38;5;252m" .. part2 .. "\27[0m",
  }, "\n")
  assert_texts(ch.extract(vt, { agent = "agy", columns = 80 }), {
    part1 .. part2,
  })
end)

-- == 7. Section ordering (newest command/turn first, top-to-bottom inside) ===

test("shell commands: most recent command top-to-bottom, then earlier commands reverse-chronological", function()
  local vt = table.concat({
    "\27[32m❯\27[0m first\27[20C\27[58:2:1:2:3m~/repo\27[59m",
    "  `cmd1-a`",
    "  `cmd1-b`",
    "\27[32m❯\27[0m second\27[20C\27[58:2:1:2:3m~/repo\27[59m",
    "  `cmd2-a`",
    "  `cmd1-b`",
    "  `cmd2-b`",
    "\27[32m❯\27[0m jj new\27[20C\27[58:2:1:2:3m~/repo\27[59m",
    "submodules out of sync:",
    "  libs/sub-a:",
    "    At 111111111111 (1 commit(s) ahead of pin 222222222222).",
    "    Sync submodule to pinned commit:",
    "      \27[58:2:1:2:4mgit -C /repo submodule update --init -- libs/sub-a\27[59m",
    "    Or, if you moved the submodule, commit the new pin:",
    "      \27[58:2:1:2:4mgit -C /repo add -- libs/sub-a && git -C /repo commit\27[59m",
    "\27[32m❯\27[0m \27[20C\27[58:2:1:2:3m~/repo\27[59m",
  }, "\n")
  assert_texts(ch.extract(vt), {
    "git -C /repo submodule update --init -- libs/sub-a",
    "git -C /repo add -- libs/sub-a && git -C /repo commit",
    "cmd2-a",
    "cmd1-b",
    "cmd2-b",
    "cmd1-a",
  })
end)

test("multi-turn agent output: newest turn top-to-bottom, then earlier turn top-to-bottom", function()
  -- Claude
  local claude_vt = table.concat({
    "\27[0m\27[48;2;50;50;50m  turn one\27[0m",
    "\27[0m\27[48;2;50;50;50m  continued\27[0m",
    "\27[2C\27[0m\27[38;2;177;185;249mturn1-first\27[0m",
    "",
    "\27[2C\27[0m\27[38;2;177;185;249mturn1-second\27[0m",
    "\27[0m\27[48;2;50;50;50m  turn two\27[0m",
    "\27[2C\27[0m\27[38;2;177;185;249mturn2-first\27[0m",
    "",
    "\27[2C\27[0m\27[38;2;177;185;249mturn2-second\27[0m",
    "❯ ",
  }, "\n")
  assert_texts(ch.extract(claude_vt, { agent = "claude", columns = 80 }), {
    "turn2-first",
    "turn2-second",
    "turn1-first",
    "turn1-second",
  })

  -- Codex
  local codex_vt = table.concat({
    "\27[0m\27[48;2;74;77;84m  turn one\27[0m",
    "  \27[0m\27[38;2;137;180;250mturn1-first\27[0m",
    " ",
    "  \27[0m\27[38;2;137;180;250mturn1-second\27[0m",
    "\27[0m\27[48;2;74;77;84m  turn two\27[0m",
    "  \27[0m\27[38;2;137;180;250mturn2-first\27[0m",
    " ",
    "  \27[0m\27[38;2;137;180;250mturn2-second\27[0m",
    "\27[0m\27[48;2;65;69;76m› Ask Codex to do anything\27[0m",
  }, "\n")
  assert_texts(ch.extract(codex_vt, { agent = "codex", columns = 80 }), {
    "turn2-first",
    "turn2-second",
    "turn1-first",
    "turn1-second",
  })

  -- Agy
  local agy_vt = table.concat({
    "\27[0m\27[1m\27[38;5;4m> turn one\27[0m",
    "    \27[0m\27[38;5;252mturn1-first\27[0m",
    "",
    "    \27[0m\27[38;5;252mturn1-second\27[0m",
    "\27[0m\27[1m\27[38;5;4m> turn two\27[0m",
    "    \27[0m\27[38;5;252mturn2-first\27[0m",
    "",
    "    \27[0m\27[38;5;252mturn2-second\27[0m",
  }, "\n")
  assert_texts(ch.extract(agy_vt, { agent = "agy", columns = 80 }), {
    "turn2-first",
    "turn2-second",
    "turn1-first",
    "turn1-second",
  })
end)

print(string.format("Passed %d tests, %d failed.", passed, failed))
if failed > 0 then os.exit(1) end
