#!/usr/bin/env python3

import argparse
from bisect import bisect_left
import copy
from dataclasses import dataclass
from decimal import Decimal, InvalidOperation
from fractions import Fraction
import math
import re
import sys

ASS_TAG_RE = re.compile(r'\{\\.*?\}')
HTML_VOID_ELEMENTS = frozenset(
    {
        'area',
        'base',
        'br',
        'col',
        'embed',
        'hr',
        'img',
        'input',
        'link',
        'meta',
        'param',
        'source',
        'track',
        'wbr',
    }
)
HTML_TAG_NAMES = (
    'a|abbr|address|area|article|aside|audio|b|base|bdi|bdo|big|blockquote|'
    'body|br|button|canvas|caption|center|cite|code|col|colgroup|data|'
    'datalist|dd|del|details|dfn|dialog|div|dl|dt|em|embed|fieldset|'
    'figcaption|figure|font|footer|form|h[1-6]|head|header|hgroup|hr|html|i|'
    'iframe|img|input|ins|kbd|label|legend|li|link|main|map|mark|menu|meta|'
    'meter|nav|noscript|object|ol|optgroup|option|output|p|param|picture|pre|'
    'progress|q|rb|rp|rt|rtc|ruby|s|samp|script|search|section|select|slot|'
    'small|source|span|strike|strong|style|sub|summary|sup|table|tbody|td|'
    'template|textarea|tfoot|th|thead|time|title|tr|track|tt|u|ul|var|video|'
    'wbr'
)
HTML_BARE_ATTRS = (
    'adauctionheaders|allowfullscreen|allowpaymentrequest|alpha|alt|'
    'aria-[A-Za-z0-9_.:-]+|async|attributionsrc|autofocus|autoplay|'
    'browsingtopics|checked|compact|contenteditable|controls|credentialless|'
    'crossorigin|customelementregistry|data-[A-Za-z0-9_.:-]+|declare|default|'
    'defer|disabled|disablepictureinpicture|disableremoteplayback|download|'
    'draggable|exportparts|formnovalidate|headingreset|hidden|inert|ismap|'
    'itemscope|loop|multiple|muted|nohref|nomodule|noresize|noshade|'
    'novalidate|nowrap|open|playsinline|popover|preload|readonly|required|'
    'reversed|sandbox|scoped|seamless|selected|shadowrootclonable|'
    'shadowrootcustomelementregistry|shadowrootdelegatesfocus|'
    'shadowrootserializable|sharedstoragewritable|spellcheck|srcdoc|switch|'
    'title|translate|truespeed|typemustmatch|writingsuggestions'
)
HTML_TAG_TOKEN_RE = re.compile(
    r'<!--.*?-->|'
    rf'</({HTML_TAG_NAMES})\s*>|'
    rf'<({HTML_TAG_NAMES})\b'
    r'(?:\s+(?:'
    r'[A-Za-z_:][A-Za-z0-9_.:-]*\s*=\s*(?:"[^"]*"|\'[^\']*\'|[^\s"\'=<>`]+)'
    rf'|(?:{HTML_BARE_ATTRS})(?=[\s/>])'
    r'))*'
    r'\s*(/?)>',
    re.DOTALL | re.IGNORECASE,
)
TIME_RE = re.compile(r'^(\d+):(\d{1,2}):(\d{1,2})[,.](\d{1,6})$')
TIMESTAMP_LINE_RE = re.compile(r'^\s*\d+:\d+:\d+.*-->')

ZERO = Fraction(0)
HALF_SECOND = Fraction(1, 2)
ONE_SECOND = Fraction(1)
DELAY_AMOUNT = Fraction(1, 5)


@dataclass
class Subtitle:
    start: Fraction
    end: Fraction
    text_lines: list[str]
    has_trailing_blank: bool = True
    is_partial_stub: bool = False


def parse_srt(lines: list[str]) -> tuple[list[Subtitle | str], int]:
    """Parse SRT file into list of Subtitle objects."""
    subs: list[Subtitle | str] = []
    i = 0
    first_index: int | None = None
    while i < len(lines):
        line = lines[i].lstrip('\ufeff') if i == 0 else lines[i]
        if line.strip() == '':
            subs.append('')
            i += 1
        elif (
            i + 2 < len(lines)
            and line.strip().isdigit()
            and TIMESTAMP_LINE_RE.match(lines[i + 1])
        ):
            if first_index is None:
                first_index = int(line.strip())
            parts = lines[i + 1].split('-->')
            if len(parts) != 2:
                raise ValueError(f'Invalid SRT timestamp line: {lines[i + 1]!r}')
            start_time, end_time = [parse_time(t.strip()) for t in parts]
            k = 2
            text_lines = []
            # all lines until the next empty line are the subtitle text
            while i + k < len(lines) and lines[i + k].strip() != '':
                text_lines.append(lines[i + k].strip())
                k += 1
            has_trailing_blank = i + k < len(lines)
            subs.append(
                Subtitle(start_time, end_time, text_lines, has_trailing_blank)
            )
            i += k + (1 if has_trailing_blank else 0)
        else:
            subs.append(line.rstrip('\r\n'))
            i += 1
    return subs, first_index if first_index is not None else 1


def format_srt(subtitles: list[Subtitle | str], first_index: int) -> list[str]:
    """Format list of Subtitle objects into SRT file."""
    subtitle_number = first_index
    lines = []
    for item in subtitles:
        if isinstance(item, Subtitle):
            lines.append(f'{subtitle_number}\n')
            subtitle_number += 1
            lines.append(
                f'{time_to_str(item.start)} --> {time_to_str(item.end)}\n'
            )
            lines.extend([f'{line}\n' for line in item.text_lines])
            if item.has_trailing_blank:
                lines.append('\n')
        else:
            lines.append(f'{item}\n')
    return lines


def parse_time(s: str) -> Fraction:
    """Parse time from SRT time format into exact seconds."""
    match = TIME_RE.match(s)
    if not match:
        raise ValueError(f'Invalid SRT timestamp: {s!r}')
    hours_s, minutes_s, seconds_s, frac = match.groups()
    hours = int(hours_s)
    minutes = int(minutes_s)
    seconds = int(seconds_s)
    if minutes >= 60 or seconds >= 60:
        raise ValueError(f'Invalid SRT timestamp: {s!r}')
    whole_seconds = hours * 3_600 + minutes * 60 + seconds
    return Fraction(whole_seconds) + Fraction(int(frac), 10 ** len(frac))


def to_milliseconds(t: Fraction) -> int:
    """Convert exact seconds to whole milliseconds using half-up rounding."""
    return math.floor(t * 1_000 + HALF_SECOND)


def time_to_str(t: Fraction) -> str:
    """Convert exact seconds to SRT time format."""
    total_ms = to_milliseconds(t)
    if total_ms < 0:
        raise ValueError(f'Negative SRT timestamp: {t}')
    hours, rem = divmod(total_ms, 3_600_000)
    minutes, rem = divmod(rem, 60_000)
    seconds, milliseconds = divmod(rem, 1_000)
    return f'{hours:02}:{minutes:02}:{seconds:02},{milliseconds:03}'


def parse_shift_seconds(s: str) -> Fraction:
    """Parse a finite decimal shift in seconds into an exact Fraction."""
    try:
        parsed_float = float(s)
        dec = Decimal(s)
    except (ValueError, InvalidOperation) as exc:
        raise argparse.ArgumentTypeError(
            f'invalid shift-seconds value: {s!r}'
        ) from exc
    if not math.isfinite(parsed_float) or not dec.is_finite():
        raise argparse.ArgumentTypeError(
            f'shift-seconds value must be finite: {s!r}'
        )
    return Fraction(dec)


def next_subtitle(subtitles: list[Subtitle | str], i: int) -> Subtitle | None:
    """Return next subtitle, or None if there is no next subtitle."""
    for j in range(i + 1, len(subtitles)):
        if isinstance(subtitles[j], Subtitle):
            return subtitles[j]
    return None


def prev_subtitle(subtitles: list[Subtitle | str], i: int) -> Subtitle | None:
    """Return previous subtitle, or None if there is no previous subtitle."""
    for j in range(i - 1, -1, -1):
        if isinstance(subtitles[j], Subtitle):
            return subtitles[j]
    return None


def overlaps_by(first: Subtitle, second: Subtitle) -> Fraction:
    """Calculate overlap between two subtitles in exact seconds."""
    overlap = min(first.end, second.end) - max(first.start, second.start)
    return max(overlap, ZERO)


def _strip_html_tokens(lines: list[str]) -> list[str]:
    """Remove HTML tags and comments across cue lines, preserving line breaks."""
    return HTML_TAG_TOKEN_RE.sub(
        lambda match: '\n' * match.group(0).count('\n'), '\n'.join(lines)
    ).split('\n')


def _strip_ass_outside_html(lines: list[str]) -> list[str]:
    """Remove ASS tags while leaving HTML tags and comments untouched."""
    joined = '\n'.join(lines)
    parts: list[str] = []
    last = 0
    for match in HTML_TAG_TOKEN_RE.finditer(joined):
        parts.append(ASS_TAG_RE.sub('', joined[last : match.start()]))
        parts.append(match.group(0))
        last = match.end()
    parts.append(ASS_TAG_RE.sub('', joined[last:]))
    return ''.join(parts).split('\n')


def has_ass_annotation(sub: Subtitle, ignore_html: bool = True) -> bool:
    """Determine whether a Subtitle has ASS annotations."""
    lines = _strip_html_tokens(sub.text_lines) if ignore_html else sub.text_lines
    return any(ASS_TAG_RE.search(line) for line in lines)


def has_visible_text(sub: Subtitle, ignore_html: bool = True) -> bool:
    """Return True if the cue contains any visible text."""
    lines = _strip_html_tokens(sub.text_lines) if ignore_html else sub.text_lines
    for line in lines:
        if ASS_TAG_RE.sub('', line).strip():
            return True
    return False


def _has_unclosed_html_tag(lines: list[str]) -> bool:
    """Return True if lines contain an unclosed non-void opening HTML tag."""
    stack: list[str] = []
    for close_name, open_name, self_closing in HTML_TAG_TOKEN_RE.findall(
        '\n'.join(lines)
    ):
        if close_name:
            tag = close_name.lower()
            if tag in HTML_VOID_ELEMENTS:
                continue
            if tag in stack:
                while stack and stack[-1] != tag:
                    stack.pop()
                if stack:
                    stack.pop()
        elif open_name and not self_closing:
            tag = open_name.lower()
            if tag not in HTML_VOID_ELEMENTS:
                stack.append(tag)
    return bool(stack)


def is_open_partial_stub(sub: Subtitle, ignore_html: bool = True) -> bool:
    """Return True for a potentially truncated EOF cue containing only open
    formatting tags (e.g. an unclosed <i> or ASS tag line from a Vim selection).
    """
    return (
        not sub.has_trailing_blank
        and not has_visible_text(sub, ignore_html=ignore_html)
        and (
            has_ass_annotation(sub, ignore_html=ignore_html)
            or (ignore_html and _has_unclosed_html_tag(sub.text_lines))
        )
    )


def mark_open_partial_stubs(
    subtitles: list[Subtitle | str],
) -> list[Subtitle | str]:
    """Record partial-stub status on each cue before HTML stripping runs."""
    for item in subtitles:
        if isinstance(item, Subtitle):
            item.is_partial_stub = is_open_partial_stub(item)
    return subtitles


def _is_stub(sub: Subtitle, ignore_html: bool = True) -> bool:
    return sub.is_partial_stub or is_open_partial_stub(
        sub, ignore_html=ignore_html
    )


def _merge_intervals(
    intervals: list[tuple[Fraction, Fraction]],
) -> list[tuple[Fraction, Fraction]]:
    """Merge a list of [start, end] intervals into sorted disjoint intervals."""
    valid = [(s, e) for s, e in intervals if e > s]
    if not valid:
        return []
    valid.sort()
    merged = [valid[0]]
    for start, end in valid[1:]:
        prev_start, prev_end = merged[-1]
        if start <= prev_end:
            merged[-1] = (prev_start, max(prev_end, end))
        else:
            merged.append((start, end))
    return merged


def _insert_interval(
    merged: list[tuple[Fraction, Fraction]],
    ends: list[Fraction],
    start: Fraction,
    end: Fraction,
) -> None:
    """Insert [start, end] into a sorted disjoint interval list."""
    if end <= start:
        return
    idx = bisect_left(ends, start)
    left = idx
    right = idx
    new_start, new_end = start, end
    while right < len(merged) and merged[right][0] <= new_end:
        new_start = min(new_start, merged[right][0])
        new_end = max(new_end, merged[right][1])
        right += 1
    merged[left:right] = [(new_start, new_end)]
    ends[left:right] = [new_end]


def _overlapping_intervals(
    start: Fraction,
    end: Fraction,
    merged: list[tuple[Fraction, Fraction]],
    ends: list[Fraction],
) -> list[tuple[Fraction, Fraction]]:
    """Return intervals from a sorted disjoint list that overlap [start, end]."""
    idx = bisect_left(ends, start)
    result: list[tuple[Fraction, Fraction]] = []
    while idx < len(merged) and merged[idx][0] < end:
        if merged[idx][1] > start:
            result.append(merged[idx])
        idx += 1
    return result


def _longest_uncovered_segment(
    start: Fraction,
    end: Fraction,
    plain_intervals: list[tuple[Fraction, Fraction]],
    plain_ends: list[Fraction],
    ass_intervals: list[tuple[Fraction, Fraction]],
    ass_ends: list[Fraction],
) -> tuple[Fraction, Fraction] | None:
    """Return the longest sub-interval of [start, end] outside all blockers."""
    if end <= start:
        return None
    blockers = _merge_intervals(
        _overlapping_intervals(start, end, plain_intervals, plain_ends)
        + _overlapping_intervals(start, end, ass_intervals, ass_ends)
    )
    cursor = start
    best: tuple[Fraction, Fraction] | None = None
    best_len = ZERO
    for occ_start, occ_end in blockers:
        if occ_start > cursor:
            seg_len = occ_start - cursor
            if seg_len > best_len:
                best = (cursor, occ_start)
                best_len = seg_len
        cursor = max(cursor, occ_end)
        if cursor >= end:
            break
    if cursor < end:
        seg_len = end - cursor
        if seg_len > best_len:
            best = (cursor, end)
    return best


def _sort_contiguous_subtitles(
    items: list[Subtitle | str],
) -> list[Subtitle | str]:
    """Sort contiguous complete Subtitle runs by start time without crossing str
    or a potentially truncated trailing cue (has_trailing_blank=False).
    """
    def flush(run: list[Subtitle], out: list[Subtitle | str]) -> None:
        if not run:
            return
        run.sort(key=lambda sub: sub.start)
        out.extend(run)

    result: list[Subtitle | str] = []
    run: list[Subtitle] = []
    for item in items:
        if isinstance(item, Subtitle):
            if item.has_trailing_blank:
                run.append(item)
            else:
                flush(run, result)
                run = []
                result.append(item)
        else:
            flush(run, result)
            run = []
            result.append(item)
    flush(run, result)
    return result


def remove_overlap(
    subtitles: list[Subtitle | str], ignore_html: bool = True
) -> list[Subtitle | str]:
    """Trim ASS-annotated subtitles to remove overlap and drop cues <= 0.5s."""
    plain_intervals = _merge_intervals(
        [
            (item.start, item.end)
            for item in subtitles
            if isinstance(item, Subtitle)
            and not _is_stub(item, ignore_html=ignore_html)
            and not has_ass_annotation(item, ignore_html=ignore_html)
            and has_visible_text(item, ignore_html=ignore_html)
        ]
    )
    plain_ends = [end for _, end in plain_intervals]
    ass_intervals: list[tuple[Fraction, Fraction]] = []
    ass_ends: list[Fraction] = []

    result: list[Subtitle | str] = []
    for item in subtitles:
        if (
            not isinstance(item, Subtitle)
            or not has_ass_annotation(item, ignore_html=ignore_html)
            or _is_stub(item, ignore_html=ignore_html)
        ):
            result.append(item)
            continue
        best = _longest_uncovered_segment(
            item.start,
            item.end,
            plain_intervals,
            plain_ends,
            ass_intervals,
            ass_ends,
        )
        if best is not None and (best[1] - best[0]) > HALF_SECOND:
            kept = Subtitle(
                best[0],
                best[1],
                list(item.text_lines),
                item.has_trailing_blank,
                item.is_partial_stub,
            )
            result.append(kept)
            _insert_interval(ass_intervals, ass_ends, kept.start, kept.end)
    return _sort_contiguous_subtitles(result)


def remove_html(subtitles: list[Subtitle | str]) -> list[Subtitle | str]:
    for item in subtitles:
        if isinstance(item, Subtitle) and not _is_stub(item):
            item.text_lines = _strip_html_tokens(item.text_lines)
    return subtitles


def shift_seconds(
    subtitles: list[Subtitle | str], seconds: Fraction | float | int | str
) -> list[Subtitle | str]:
    delta = (
        seconds
        if isinstance(seconds, Fraction)
        else Fraction(Decimal(str(seconds)))
    )
    result: list[Subtitle | str] = []
    for item in subtitles:
        if not isinstance(item, Subtitle):
            result.append(item)
            continue
        new_start = max(item.start + delta, ZERO)
        new_end = item.end + delta
        if to_milliseconds(new_end) > to_milliseconds(new_start):
            result.append(
                Subtitle(
                    new_start,
                    new_end,
                    list(item.text_lines),
                    item.has_trailing_blank,
                    item.is_partial_stub,
                )
            )
    return result


def remove_ass_annotations(
    subtitles: list[Subtitle | str], ignore_html: bool = True
) -> list[Subtitle | str]:
    for item in subtitles:
        if isinstance(item, Subtitle) and not _is_stub(
            item, ignore_html=ignore_html
        ):
            if ignore_html:
                item.text_lines = _strip_ass_outside_html(item.text_lines)
            else:
                item.text_lines = [
                    ASS_TAG_RE.sub('', line) for line in item.text_lines
                ]
    return subtitles


def drop_invisible_subtitles(
    subtitles: list[Subtitle | str],
) -> list[Subtitle | str]:
    """Drop cues with no visible text unless they are an open partial stub."""
    result: list[Subtitle | str] = []
    for item in subtitles:
        if (
            isinstance(item, Subtitle)
            and not has_visible_text(item)
            and not _is_stub(item)
        ):
            continue
        result.append(item)
    return result


def remove_empty_subtitles(
    subtitles: list[Subtitle | str],
) -> list[Subtitle | str]:
    """Strip blank lines inside cues and drop cues with no remaining text."""
    result: list[Subtitle | str] = []
    for item in subtitles:
        if not isinstance(item, Subtitle):
            result.append(item)
            continue
        cleaned_lines = [line.strip() for line in item.text_lines if line.strip()]
        if cleaned_lines:
            result.append(
                Subtitle(
                    item.start,
                    item.end,
                    cleaned_lines,
                    item.has_trailing_blank,
                    item.is_partial_stub,
                )
            )
    return result


def drop_zero_duration_subtitles(
    subtitles: list[Subtitle | str],
) -> list[Subtitle | str]:
    """Drop cues whose endpoints collapse to zero or negative ms duration."""
    result: list[Subtitle | str] = []
    for item in subtitles:
        if (
            isinstance(item, Subtitle)
            and to_milliseconds(item.end) <= to_milliseconds(item.start)
        ):
            continue
        result.append(item)
    return result


def merge_highly_overlapping_subtitles(
    subtitles: list[Subtitle | str], ignore_html: bool = True
) -> list[Subtitle | str]:
    result: list[Subtitle | str] = []
    last_sub_idx: int | None = None
    group_inter: tuple[Fraction, Fraction] | None = None
    group_min_len: Fraction | None = None
    group_max_len: Fraction | None = None

    for item in subtitles:
        if (
            isinstance(item, Subtitle)
            and not _is_stub(item, ignore_html=ignore_html)
            and last_sub_idx is not None
            and group_inter is not None
            and group_min_len is not None
            and group_max_len is not None
        ):
            first = result[last_sub_idx]
            assert isinstance(first, Subtitle)
            second = item
            inter_start = max(group_inter[0], second.start)
            inter_end = min(group_inter[1], second.end)
            common_overlap = max(inter_end - inter_start, ZERO)
            second_len = second.end - second.start
            candidate_min_len = min(group_min_len, second_len)
            candidate_max_len = max(group_max_len, second_len)
            if (
                common_overlap > ZERO
                and common_overlap * 2 >= candidate_max_len
                and (candidate_min_len - common_overlap) < HALF_SECOND
            ):
                result[last_sub_idx] = Subtitle(
                    start=min(first.start, second.start),
                    end=max(first.end, second.end),
                    text_lines=first.text_lines + second.text_lines,
                    has_trailing_blank=second.has_trailing_blank,
                )
                del result[last_sub_idx + 1 :]
                group_inter = (inter_start, inter_end)
                group_min_len = candidate_min_len
                group_max_len = candidate_max_len
                continue
        result.append(item)
        if isinstance(item, Subtitle):
            last_sub_idx = len(result) - 1
            group_inter = (item.start, item.end)
            cue_len = item.end - item.start
            group_min_len = cue_len
            group_max_len = cue_len
        elif item != '':
            last_sub_idx = None
            group_inter = None
            group_min_len = None
            group_max_len = None
    return result


# extends subtitles that are missing precise timing info by up to 1 second in
# either direction
def extend_subtitles(
    subtitles: list[Subtitle | str],
) -> list[Subtitle | str]:
    result = copy.deepcopy(subtitles)

    def extend_run(run_indices: list[int]) -> None:
        if not run_indices:
            return
        can_extend_start = run_indices[0] == 0
        can_extend_end = all(
            item == '' for item in result[run_indices[-1] + 1 :]
        )
        chron = sorted(run_indices, key=lambda idx: result[idx].start)
        m = len(chron)
        next_min_start: list[Fraction | None] = [None] * m
        running_min_start: Fraction | None = None
        for pos in range(m - 1, -1, -1):
            curr = result[chron[pos]]
            assert isinstance(curr, Subtitle)
            next_min_start[pos] = running_min_start
            running_min_start = (
                curr.start
                if running_min_start is None
                else min(running_min_start, curr.start)
            )

        max_prev_end: Fraction | None = None
        for pos, idx in enumerate(chron):
            curr = result[idx]
            assert isinstance(curr, Subtitle)
            start_delta = ZERO
            end_delta = ZERO
            if pos == 0:
                if can_extend_start:
                    start_delta = min(curr.start, ONE_SECOND)
            elif max_prev_end is not None and max_prev_end < curr.start:
                start_delta = min(curr.start - max_prev_end, ONE_SECOND)
            if pos + 1 == m:
                if can_extend_end:
                    end_delta = ONE_SECOND
            elif next_min_start[pos] is not None and curr.end < next_min_start[pos]:
                # leave half of the gap for the following subtitle
                end_delta = min(
                    (next_min_start[pos] - curr.end) / 2, ONE_SECOND
                )
            curr.start -= start_delta
            curr.end += end_delta
            max_prev_end = (
                curr.end
                if max_prev_end is None
                else max(max_prev_end, curr.end)
            )

    run_indices: list[int] = []
    for i, item in enumerate(result):
        if isinstance(item, Subtitle):
            run_indices.append(i)
        elif item != '':
            extend_run(run_indices)
            run_indices = []
    extend_run(run_indices)
    return result


# delay subtitles that start at the same time as the previous one finishes and
# extend the end time of the previous subtitle slightly
# this is desirable when times have all been rounded to the second & thus the
# subtitles disappear before the line has finished being read sometimes
def delay_same_end_start(
    subtitles: list[Subtitle | str],
) -> list[Subtitle | str]:
    result = copy.deepcopy(subtitles)
    indexed = [
        (curr.start, curr.end, idx)
        for idx, curr in enumerate(result)
        if isinstance(curr, Subtitle)
    ]
    indexed.sort(key=lambda entry: entry[0])
    starts = [entry[0] for entry in indexed]

    # Store the top 3 (end, idx) pairs in each prefix so we can exclude both
    # prev and curr and check overlap with [prev.end, new_boundary) in O(log n).
    prefix_top3: list[list[tuple[Fraction, int]]] = []
    top3: list[tuple[Fraction, int]] = []
    for _, end, idx in indexed:
        top3 = sorted(top3 + [(end, idx)], key=lambda x: x[0], reverse=True)[:3]
        prefix_top3.append(top3)

    prev_idx: int | None = None
    for i, curr in enumerate(result):
        if not isinstance(curr, Subtitle):
            continue
        if prev_idx is not None:
            prev = result[prev_idx]
            assert isinstance(prev, Subtitle)
            if prev.end == curr.start:
                new_boundary = curr.start + DELAY_AMOUNT
                if to_milliseconds(new_boundary) < to_milliseconds(curr.end):
                    hi = bisect_left(starts, new_boundary)
                    has_conflict = False
                    if hi > 0:
                        for _, other_idx in prefix_top3[hi - 1]:
                            if other_idx == prev_idx or other_idx == i:
                                continue
                            other = result[other_idx]
                            assert isinstance(other, Subtitle)
                            if (
                                other.start < new_boundary
                                and other.end > prev.end
                            ):
                                has_conflict = True
                                break
                    if not has_conflict:
                        prev.end = new_boundary
                        curr.start = new_boundary
        prev_idx = i
    return result


def main():
    parser = argparse.ArgumentParser(
        description=(
            'Clean up utilities for SRT files especially ones that were '
            'converted from ASS files (i.e. with ffmpeg)'
        )
    )
    parser.add_argument(
        '--input-file', '-i', help='input file (default is stdin)'
    )
    parser.add_argument(
        '--output-file', '-o', help='output file (default is stdout)'
    )
    parser.add_argument(
        '--no-overlap',
        action='store_false',
        dest='remove_overlap',
        help="don't remove overlapping ass subtitles",
    )
    parser.add_argument(
        '--no-html',
        action='store_false',
        dest='remove_html',
        help="don't remove HTML tags",
    )
    parser.add_argument(
        '--shift-seconds',
        type=parse_shift_seconds,
        help=(
            'shift SRT file by the specified number of seconds '
            '(to shift only part of a file use as a vim filter)'
        ),
    )
    parser.add_argument(
        '--merge-overlap',
        action='store_true',
        help='merge subtitles that overlap by a substantial amount',
    )
    parser.add_argument(
        '--extend-subtitles',
        action='store_true',
        help=(
            'for subtitles that are missing precise timing info: extend every '
            'subtitle backwards and forwards somewhat if possible'
        ),
    )
    parser.add_argument(
        '--delay-same-end-start',
        action='store_true',
        help=(
            'for subtitles that are missing precise timing info: delay '
            'subtitles that start and end at the same time'
        ),
    )
    args = parser.parse_args()

    if args.input_file:
        with open(args.input_file, 'r', encoding='utf-8') as file:
            subtitles, first_index = parse_srt(file.readlines())
    else:
        subtitles, first_index = parse_srt(sys.stdin.readlines())

    subtitles = mark_open_partial_stubs(subtitles)
    subtitles = drop_invisible_subtitles(subtitles)
    if args.remove_html:
        subtitles = remove_html(subtitles)
    ignore_html = not args.remove_html
    if args.shift_seconds:
        subtitles = shift_seconds(subtitles, args.shift_seconds)
    subtitles = drop_zero_duration_subtitles(subtitles)
    if args.remove_overlap:
        subtitles = remove_overlap(subtitles, ignore_html=ignore_html)
    if args.merge_overlap:
        subtitles = merge_highly_overlapping_subtitles(
            subtitles, ignore_html=ignore_html
        )
    if args.extend_subtitles:
        subtitles = extend_subtitles(subtitles)
    if args.delay_same_end_start:
        subtitles = delay_same_end_start(subtitles)
    subtitles = remove_ass_annotations(subtitles, ignore_html=ignore_html)
    subtitles = remove_empty_subtitles(subtitles)
    subtitles = drop_zero_duration_subtitles(subtitles)

    formatted = format_srt(subtitles, first_index)
    if args.output_file:
        with open(args.output_file, 'w', encoding='utf-8') as file:
            file.writelines(formatted)
    else:
        sys.stdout.writelines(formatted)


if __name__ == '__main__':
    main()
