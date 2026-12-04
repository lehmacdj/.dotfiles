"""Open kitty's scrollback pager with zsh's RPROMPT stripped out.

zsh/prompt.zsh tags RPROMPT with a sentinel underline color (58:2:1:2:3) while
underline stays off, making it invisible in the terminal and normal scrollback
but uniquely identifiable in kitty's ANSI scrollback output.
"""

import re
from typing import List

from kittens.tui.handler import result_handler
from kitty.boss import Boss

# Matches any CSI SGR sequence setting the sentinel underline color 58:2:1:2:3.
_RPROMPT_MARKER_RE = re.compile(
    r"\x1b\[(?:[0-9;:]*;)?58:2:1:2:3(?:;[0-9;:]*)?m"
)

# Matches trailing padding spaces and empty soft-wrap continuations (\r + SGR)
# left between the command line and RPROMPT.
_TRAILING_PADDING_RE = re.compile(r"(?: |\r(?:\x1b\[[0-9;:]*m)*)+$")


def strip_rprompt(text: str) -> str:
    """Strip marked RPROMPT segments and their padding from ANSI scrollback."""
    out: List[str] = []
    for line in text.split("\r\n"):
        match = _RPROMPT_MARKER_RE.search(line)
        if match is None:
            out.append(line)
            continue
        trailing_cr = "\r" if line.endswith("\r") else ""
        prefix = _TRAILING_PADDING_RE.sub("", line[: match.start()])
        if prefix and not prefix.endswith("\x1b[m"):
            prefix += "\x1b[m"
        out.append(prefix + trailing_cr)
    return "\r\n".join(out)


def main(args: List[str]) -> str:
    return ""


@result_handler(no_ui=True)
def handle_result(
    args: List[str], answer: str, target_window_id: int, boss: Boss
) -> None:
    window = boss.window_id_map.get(target_window_id)
    if window is None:
        return
    text = window.as_text(
        as_ansi=True, add_history=True, add_wrap_markers=True
    )
    text = strip_rprompt(text)
    data = window.pipe_data(text, has_wrap_markers=True)
    cursor_on_screen = (
        window.screen.scrolled_by < window.screen.lines - window.screen.cursor.y
    )
    boss.display_scrollback(
        window,
        data["text"],
        max(1, data["input_line_number"]),
        report_cursor=cursor_on_screen,
    )
