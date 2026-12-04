# Shared bash+zsh path formatter for prompts, statuslines, and terminal titles.
# Parallel Lua implementation: nvim.symconfig/lua/my/title.lua
#
# Usage (sourced):
#   format_path [--color=none|ansi|zsh] [path]   # stores result in $REPLY
#
# Output format (matches nvim.symconfig/lua/my/title.lua):
#   Wiki dir:                   📝 wiki ✨
#   VCS repo directly in ~:     ~/repo  or  ~/repo▶︎subpath  (max 3 segs)
#   VCS repo elsewhere:         …/repo  or  …/repo▶︎subpath  (max 3 segs)
#   Home-relative (<=4 segs):   ~  or  ~/path
#   Absolute path (<=4 segs):   /  or  /path
#   Fallback (>4 segs):         …/last/4/segments
#
# With --color=ansi or --color=zsh, the repo name is highlighted in magenta
# (path in bold blue) and `/` is used between repo and subpath instead of `▶︎`.

_format_path_tail() {
  local rest="$1" max="$2" out="" count=0
  while [ "${rest#/}" != "$rest" ]; do rest="${rest#/}"; done
  while [ "${rest%/}" != "$rest" ]; do rest="${rest%/}"; done
  while [ -n "$rest" ] && [ "$count" -lt "$max" ]; do
    case "$rest" in
      */*)
        out="${rest##*/}${out:+/$out}"
        rest="${rest%/*}"
        while [ "${rest%/}" != "$rest" ]; do rest="${rest%/}"; done
        ;;
      *)
        out="${rest}${out:+/$out}"
        rest=""
        ;;
    esac
    count=$((count + 1))
  done
  if [ -n "$rest" ]; then
    _fp_truncated=1
    REPLY="…/$out"
  else
    _fp_truncated=0
    REPLY="$out"
  fi
}

_format_path_is_wiki() {
  local p="$1" home="$2"
  case "$p" in
    "$home/wiki"|"$home/wiki/"*) return 0 ;;
  esac
  # Check 4th path segment under $HOME (e.g. iCloud Drive wiki); resolve
  # symlinks in-process when running under zsh.
  local check="$p" h="$home"
  if [ -n "${ZSH_VERSION-}" ]; then
    check="${p:A}"
    h="${home:A}"
  fi
  case "$check" in
    "$h"/*) ;;
    *) return 1 ;;
  esac
  local rest="${check#"$h"/}" seg="" i=0
  while [ -n "$rest" ] && [ "$i" -lt 4 ]; do
    case "$rest" in
      */*) seg="${rest%%/*}"; rest="${rest#*/}" ;;
      *) seg="$rest"; rest="" ;;
    esac
    i=$((i + 1))
  done
  [ "$i" -eq 4 ] && [ "$seg" = "wiki" ]
}

format_path() {
  local color="none"
  while [ $# -gt 0 ]; do
    case "$1" in
      --color=none|--color=ansi|--color=zsh)
        color="${1#--color=}"
        shift
        ;;
      --color)
        case "${2-}" in
          none|ansi|zsh) color="$2"; shift 2 ;;
          *) color="ansi"; shift ;;
        esac
        ;;
      --)
        shift
        break
        ;;
      -*)
        printf 'format_path: unknown option: %s\n' "$1" >&2
        return 1
        ;;
      *)
        break
        ;;
    esac
  done

  local p="${1:-$PWD}"
  local home="$HOME"

  # Convert to absolute path if needed
  case "$p" in
    /*) ;;
    *) p="$PWD/$p" ;;
  esac

  # Strip trailing slashes (except root `/`)
  while [ "$p" != "/" ] && [ "${p%/}" != "$p" ]; do
    p="${p%/}"
  done

  local c_path="" c_repo="" c_sub="" c_reset="" repo_sep="▶︎"
  case "$color" in
    ansi)
      c_path=$'\033[1m\033[34m'
      c_repo=$'\033[35m'
      c_sub=$'\033[34m'
      c_reset=$'\033[0m'
      repo_sep="/"
      ;;
    zsh)
      c_path='%B%F{blue}'
      c_repo='%f%F{magenta}'
      c_sub='%f%F{blue}'
      c_reset='%f%b'
      repo_sep="/"
      ;;
  esac

  local _fp_truncated=0

  # Special case for wiki
  if _format_path_is_wiki "$p" "$home"; then
    REPLY="${c_path}📝 wiki ✨${c_reset}"
    return 0
  fi

  # Find nearest VCS root (.git or .jj; -e handles worktree/submodule .git files)
  local dir="$p" vcs_root=""
  while [ "$dir" != "/" ] && [ -n "$dir" ]; do
    if [ -e "$dir/.git" ] || [ -e "$dir/.jj" ]; then
      vcs_root="$dir"
      break
    fi
    case "$dir" in
      */*) dir="${dir%/*}"; [ -n "$dir" ] || dir="/" ;;
      *) dir="" ;;
    esac
  done

  if [ -n "$vcs_root" ]; then
    local repo_dir="${vcs_root##*/}"
    local vcs_parent="${vcs_root%/*}"
    [ -n "$vcs_parent" ] || vcs_parent="/"
    local prefix="…/"
    [ "$vcs_parent" = "$home" ] && prefix="~/"

    local subpath=""
    if [ "$p" != "$vcs_root" ]; then
      subpath="${p#"$vcs_root"/}"
      _format_path_tail "$subpath" 3
      subpath="$REPLY"
    fi

    if [ "$color" = "zsh" ]; then
      repo_dir="${repo_dir//\%/%%}"
      subpath="${subpath//\%/%%}"
    fi

    if [ -n "$subpath" ]; then
      REPLY="${c_path}${prefix}${c_repo}${repo_dir}${c_sub}${repo_sep}${subpath}${c_reset}"
    else
      REPLY="${c_path}${prefix}${c_repo}${repo_dir}${c_reset}"
    fi
    return 0
  fi

  # Non-VCS path formatting
  local plain=""
  if [ "$p" = "$home" ]; then
    plain="~"
  elif [ "$p" = "/" ]; then
    plain="/"
  else
    case "$p" in
      "$home"/*)
        local home_sub="${p#"$home"/}"
        _format_path_tail "$home_sub" 4
        if [ "$_fp_truncated" -eq 0 ]; then
          plain="~/$REPLY"
        else
          _format_path_tail "$p" 4
          plain="$REPLY"
        fi
        ;;
      *)
        _format_path_tail "$p" 4
        if [ "$_fp_truncated" -eq 0 ]; then
          plain="/$REPLY"
        else
          plain="$REPLY"
        fi
        ;;
    esac
  fi

  if [ "$color" = "zsh" ]; then
    plain="${plain//\%/%%}"
  fi
  REPLY="${c_path}${plain}${c_reset}"
}
