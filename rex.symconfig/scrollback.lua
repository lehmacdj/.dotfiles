-- Scrollback without RPROMPT in a pager, in a floating pane over the tab.

local panes = require("panes")

-- zsh/prompt.zsh tags RPROMPT with this invisible underline color. It lets us
-- strip RPROMPT, and also find the prompt lines.
local pager = [=[
rex="${REX_BIN_DIR:+$REX_BIN_DIR/}rex"
"$rex" capture -b "$1" --format=vt --trim | perl -e '
  my ($mode) = @ARGV;
  my $tag = qr/\e\[(?:[0-9;:]*;)?58[;:]2[;:]1[;:]2[;:]3(?:;[0-9;:]*)?m/;
  my @lines = map { s/\r?\n\z//r } <STDIN>;
  if ($mode eq "last") {
    my @prompts = grep { $lines[$_] =~ $tag } 0 .. $#lines;
    # the last prompt is the one waiting for input
    @lines = @lines[$prompts[-2] + 1 .. $prompts[-1] - 1] if @prompts > 1;
  }
  for (@lines) {
    s/(?:\e\[[0-9;:]*m| )*$tag.*/\e[m/;
    print "$_\n";
  }
' "$2" | less -R $3
]=]

local function open_pager(block_id, mode, less_args)
  panes.check(rex.session.new_layer({
    bounds = { 0, 0, 1, 1 },
    focus = true,
    layout = rex.layout.block({
      flavor = "com.superlogical.terminal.shell",
      options = { command = { "sh", "-c", pager, "sh", block_id, mode, less_args } },
    }),
  }))
end

rex.action({
  name = "show_scrollback",
  title = "Show Scrollback Without RPROMPT",
  category = "Pane",
  run = function(ctx)
    open_pager(panes.focused(ctx), "all", "+G")
  end,
})

rex.action({
  name = "show_last_output",
  title = "Show Last Command Output in Pager",
  category = "Pane",
  run = function(ctx)
    open_pager(panes.focused(ctx), "last", "+g")
  end,
})
