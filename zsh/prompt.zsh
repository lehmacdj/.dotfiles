# Native async zsh prompt.
# Replaces starship with zero-fork prompt redraws, zstat-based VCS caching,
# and zle -F async updates.
#
# Shared definitions:
# - Path formatting: shell/format-path.sh (parallel: nvim.symconfig/lua/my/title.lua)
# - jj revset/template aliases `tug_from()`, `tug_pending()` and
#   `format_bookmark_name(commit, bookmark)`: jj.symconfig/config.toml
#   (`tug_from()` is also used by bin/jj-tug)

zmodload -F zsh/datetime p:EPOCHREALTIME
zmodload -F zsh/parameter p:jobstates
zmodload -F zsh/stat b:zstat

autoload -Uz add-zsh-hook add-zle-hook-widget

#
# === Teardown on Reload ===
#

# Sourcing this file again (by hand, or by prompt_hot_reload below when the
# file changes) first removes everything the previous load defined, so names
# deleted from this file don't linger. This relies on every function and
# global defined here being named _prompt_* or _p_*. The exceptions are
# prompt_hot_reload, which runs this teardown and so must survive it (zsh
# keeps running a function's old body when it is redefined), and PROMPT,
# RPROMPT and PROMPT2, which are reassigned below.
() {
  if [[ -n ${_prompt_async_fd-} ]]; then
    zle -F "$_prompt_async_fd" 2>/dev/null
    exec {_prompt_async_fd}<&-
  fi
  local hook
  for hook in precmd preexec chpwd zshexit; do
    add-zsh-hook -D $hook '_prompt_*'
  done
  if [[ -o interactive ]] && zmodload zsh/zle 2>/dev/null; then
    for hook in line-init keymap-select line-pre-redraw; do
      add-zle-hook-widget -D $hook '_prompt_*'
    done
  fi
  unfunction -m '_prompt_*'
  unset -m '_prompt_*' '_p_*'
}

#
# === State ===
#

typeset -g _p_left=""
typeset -g _p_right=""
typeset -g _p_jobs_seg=""
typeset -g _p_status_seg=""
typeset -g _p_char_seg=""
typeset -g _p_dir_seg=""
typeset -g _p_vcs_seg=""
typeset -g _p_mem_seg=""
typeset -g _p_batt_seg=""
typeset -g _p_dur_seg=""

typeset -gi _prompt_failed=0
typeset -gi _prompt_cmd_ran=0
typeset -gi _prompt_raw_status=0
typeset -ga _prompt_raw_pipestatus=()
typeset -g _prompt_last_mode=""

typeset -g _prompt_cur_kind=""
typeset -g _prompt_cur_root=""

# Per-repo VCS caches (in-memory, keyed by resolved repo root)
typeset -gA _prompt_vcs_cache=()
typeset -gA _prompt_jj_key_cache=()

typeset -g _prompt_async_fd=""
typeset -gi _prompt_async_gen=0
typeset -gi _prompt_async_pending=0

# TTL caches for memory / battery (seconds)
typeset -gF _prompt_mem_ts=0
typeset -gF _prompt_batt_ts=0
typeset -gi _prompt_mem_ttl=15
typeset -gi _prompt_batt_ttl=30
typeset -g _prompt_mem_total=""

# Max width for formatted bookmark / branch names
typeset -gi _prompt_vcs_max_len=24

#
# === Formatting Helpers ===
#

_prompt_format_duration() {
  emulate -L zsh
  local -i secs=$1
  local -i d=$(( secs / 86400 ))
  local -i h=$(( (secs % 86400) / 3600 ))
  local -i m=$(( (secs % 3600) / 60 ))
  local -i s=$(( secs % 60 ))
  local out=""
  (( d )) && out+="${d}d"
  (( h )) && out+="${h}h"
  (( m )) && out+="${m}m"
  (( s || !d && !h && !m )) && out+="${s}s"
  REPLY=$out
}

# Join bookmark names with "," up to $_prompt_vcs_max_len chars.
# Truncates at a "," boundary with ",…" when multiple bookmarks overflow;
# if the first/only bookmark itself exceeds the limit, truncates it directly
# to $_prompt_vcs_max_len chars with "…" (no comma).
_prompt_format_bookmarks() {
  emulate -L zsh
  local -i max=$_prompt_vcs_max_len
  if (( $# == 0 )); then
    REPLY=""
    return
  fi

  local b1=$1
  if (( $# == 1 )); then
    if (( ${#b1} > max )); then
      REPLY="${b1[1,$((max - 1))]}…"
    else
      REPLY=$b1
    fi
    return
  fi

  # With multiple bookmarks, if b1 alone leaves no room for ",…" (+2), truncate
  # b1 directly to $max chars so the result never exceeds $_prompt_vcs_max_len.
  if (( ${#b1} + 2 > max )); then
    REPLY="${b1[1,$((max - 1))]}…"
    return
  fi

  local out=$b1 b
  local -i i
  for (( i = 2; i <= $#; i++ )); do
    b=$argv[i]
    if (( i < $# )); then
      # Leave room for ",…" (+2) if more bookmarks follow
      if (( ${#out} + 1 + ${#b} + 2 <= max )); then
        out+=",$b"
      else
        out+=",…"
        break
      fi
    else
      if (( ${#out} + 1 + ${#b} <= max )); then
        out+=",$b"
      else
        out+=",…"
      fi
    fi
  done
  REPLY=$out
}

_prompt_format_vcs() {
  emulate -L zsh
  local label=$1 flags=$2
  local -i conflict=${3:-0}
  label=${label//\%/%%}
  local out=""
  [[ -n $label$flags ]] && out+="%F{magenta}${label}${flags}%f"
  (( conflict )) && out+="%F{red}!%f"
  if [[ -n $out ]]; then
    REPLY="%B${out}%b "
  else
    REPLY=""
  fi
}

#
# === VCS Detection & Fingerprinting (Zero-Fork) ===
#

# Sets reply=(jj|git <root>) for the nearest enclosing repo; fails if none.
# Checks .jj before .git at each directory so colocated repos use jj while a
# plain git submodule inside a jj repo uses git.
_prompt_vcs_root() {
  emulate -L zsh
  local d=${1:A}
  while :; do
    if [[ -d $d/.jj ]]; then
      reply=(jj "$d")
      return 0
    elif [[ -e $d/.git ]]; then
      reply=(git "$d")
      return 0
    fi
    [[ $d == / ]] && return 1
    d=${d:h}
  done
}

# Sets REPLY to a fingerprint that changes on any jj operation or checkout
# change (op_heads/heads IDs + working_copy/checkout inode/mtime).
# Mirrors the zstat approach in zsh/autoload/jj-submodule-check.zsh.
_prompt_jj_key() {
  emulate -L zsh
  local root=$1 repo=$1/.jj/repo
  if [[ -f $repo ]]; then
    { IFS= read -r repo || [[ -n $repo ]]; } <"$repo" 2>/dev/null || return 1
    [[ $repo == /* ]] || repo=$root/.jj/$repo
  fi
  local -A st
  local ck="-"
  if zstat -H st -- "$root/.jj/working_copy/checkout" 2>/dev/null; then
    ck="$st[inode].$st[mtime]"
  fi
  local -a ops=($repo/op_heads/heads/*(N:t))
  REPLY="$ck ${(j:,:)ops}"
}

#
# === Async Worker Calculations (Run in Background Subshell) ===
#

_prompt_worker_jj() {
  emulate -L zsh
  local root=$1 out line
  local -i behind=0 dirty=0 described=0 unpushed=0 conflict=0
  local -a bookmarks=()

  # Uses shared `tug_from()`, `tug_pending()` and
  # `format_bookmark_name(commit, bookmark)` from jj.symconfig/config.toml;
  # falls back to alias-free query (without ↑) if unavailable.
  local tmpl='if(current_working_copy && !empty && !description, "D\n")'
  tmpl+=' ++ if(current_working_copy && description, "N\n")'
  tmpl+=' ++ if(current_working_copy && conflict, "C\n")'
  tmpl+=' ++ remote_bookmarks.map(|b| if(b.tracked() && b.remote() != "git" && !b.synced(), "U\n")).join("")'
  tmpl+=' ++ if(self.contained_in("tug_pending()"), "T\n")'
  tmpl+=' ++ if(self.contained_in("tug_from()"), local_bookmarks.map(|b| "B:" ++ format_bookmark_name(self, b) ++ "\n").join(""))'

  if ! out=$(jj --no-pager --ignore-working-copy --color=never -R "$root" \
      log --no-graph \
      -r '@ | tracked_remote_bookmarks() | tug_from() | heads(tug_pending())' \
      -T "$tmpl" 2>/dev/null); then
    local fb='if(current_working_copy && !empty && !description, "D\n")'
    fb+=' ++ if(current_working_copy && description, "N\n")'
    fb+=' ++ if(current_working_copy && conflict, "C\n")'
    fb+=' ++ remote_bookmarks.map(|b| if(b.tracked() && b.remote() != "git" && !b.synced(), "U\n")).join("")'
    fb+=' ++ if(self.contained_in("heads(::@ & bookmarks())"), local_bookmarks.map(|b| "B:" ++ b.name() ++ "\n").join(""))'
    out=$(jj --no-pager --ignore-working-copy --color=never -R "$root" \
      log --no-graph \
      -r '@ | tracked_remote_bookmarks() | heads(::@ & bookmarks())' \
      -T "$fb" 2>/dev/null) || { REPLY=""; return 1; }
  fi

  for line in "${(@f)out}"; do
    case $line in
      C)   conflict=1 ;;
      D)   dirty=1 ;;
      N)   described=1 ;;
      U)   unpushed=1 ;;
      T)   behind=1 ;;
      B:*) bookmarks+=("${line#B:}") ;;
    esac
  done

  # ↑ when `jj tug` would move the bookmark up;
  # • (as for unstaged changes in git) when @ is an undescribed commit with
  # changes; ~ when @ has a description, i.e. a named commit is being edited
  local flags=""
  (( behind )) && flags+="↑"
  (( dirty )) && flags+="•"
  (( described )) && flags+="~"
  (( unpushed )) && flags+="*"

  local REPLY_BM=""
  _prompt_format_bookmarks "${bookmarks[@]}"
  REPLY_BM=$REPLY
  _prompt_format_vcs "$REPLY_BM" "$flags" "$conflict"
}

_prompt_worker_git() {
  emulate -L zsh
  local root=$1 out line
  local branch="" oid=""
  local -i unstaged=0 staged=0 unpushed=0 conflict=0

  out=$(git -C "$root" --no-optional-locks \
    status --porcelain=v2 --branch 2>/dev/null) || { REPLY=""; return 1; }

  for line in "${(@f)out}"; do
    case $line in
      "# branch.head "*)
        branch=${line#\# branch.head }
        ;;
      "# branch.oid "*)
        oid=${line#\# branch.oid }
        ;;
      "# branch.ab "*)
        local ab=${line#\# branch.ab +}
        local ahead=${ab%% *}
        (( ahead > 0 )) && unpushed=1
        ;;
      "u "*)
        conflict=1
        unstaged=1
        ;;
      # "1 XY ..." / "2 XY ...": X is the index's status, Y the worktree's;
      # "." means unchanged
      "1 "*|"2 "*)
        [[ ${line[3]} != . ]] && staged=1
        [[ ${line[4]} != . ]] && unstaged=1
        ;;
      "? "*)
        unstaged=1
        ;;
    esac
  done

  if [[ $branch == "(detached)" ]]; then
    local tag
    if tag=$(git -C "$root" --no-optional-locks \
        describe --tags --exact-match HEAD 2>/dev/null) && [[ -n $tag ]]; then
      branch="@$tag"
    elif [[ -n $oid && $oid != "(initial)" ]]; then
      branch=${oid[1,7]}
    else
      branch=""
    fi
  fi

  local -i max=$_prompt_vcs_max_len
  if (( ${#branch} > max )); then
    branch="${branch[1,$((max - 1))]}…"
  fi

  # • unstaged or untracked changes, + staged changes (both can show)
  local flags=""
  (( unstaged )) && flags+="•"
  (( staged )) && flags+="+"
  (( unpushed )) && flags+="*"
  _prompt_format_vcs "$branch" "$flags" "$conflict"
}

_prompt_worker_mem() {
  emulate -L zsh
  REPLY=""
  _worker_mem_total=""
  local -i used_pct=0

  if [[ $OSTYPE == darwin* ]]; then
    local total=$1 vmstat line
    if [[ -z $total ]]; then
      total=$(sysctl -n hw.memsize 2>/dev/null) || return 0
      _worker_mem_total=$total
    fi
    vmstat=$(vm_stat 2>/dev/null) || return 0

    local -i page_size=0 free=0 inactive=0 spec=0
    for line in "${(@f)vmstat}"; do
      case $line in
        *"page size of "*bytes*)
          page_size=${${line#*page size of }%% bytes*}
          ;;
        "Pages free:"*)
          free=${${line##* }%.}
          ;;
        "Pages inactive:"*)
          inactive=${${line##* }%.}
          ;;
        "Pages speculative:"*)
          spec=${${line##* }%.}
          ;;
      esac
    done
    (( page_size > 0 && total > 0 )) || return 0
    local -i avail=$(( (free + inactive + spec) * page_size ))
    used_pct=$(( (total - avail) * 100 / total ))
  elif [[ -r /proc/meminfo ]]; then
    local -i total_kb=0 avail_kb=0
    local k v _
    while read -r k v _; do
      case $k in
        MemTotal:)     total_kb=$v ;;
        MemAvailable:) avail_kb=$v; break ;;
      esac
    done </proc/meminfo
    (( total_kb > 0 )) || return 0
    used_pct=$(( (total_kb - avail_kb) * 100 / total_kb ))
  else
    return 0
  fi

  if (( used_pct > 90 )); then
    REPLY="%B%F{magenta}${used_pct}%%%f%b "
  fi
}

_prompt_worker_batt() {
  emulate -L zsh
  REPLY=""
  [[ $OSTYPE == darwin* ]] || return 0

  local batt_info
  batt_info=$(pmset -g batt 2>/dev/null) || return 0
  [[ $batt_info =~ '([0-9]+)%' ]] || return 0

  local -i pct=$match[1]
  (( pct < 10 )) || return 0

  # Nerd Font devicons matching Starship's battery module
  local icon='󰂑 '
  if (( pct == 0 )); then
    icon='󰂎 '
  elif [[ $batt_info == *discharging* ]]; then
    icon='󰂃 '
  elif [[ $batt_info == *charging* && $batt_info != *'not charging'* ]]; then
    icon='󰂄 '
  elif [[ $batt_info == *charged* ]]; then
    icon='󰁹 '
  fi
  REPLY="%B%F{red}${icon}${pct}%%%f%b "
}

_prompt_async_worker() {
  emulate -L zsh
  local gen=$1 need_vcs=$2 kind=$3 root=$4 jj_key=$5
  local need_mem=$6 mem_total=$7 need_batt=$8
  # NUL-delimited KEY\tVAL records so newlines in paths/names stay intact.
  local payload="GEN	$gen"$'\0'
  local REPLY=""

  if (( need_vcs )); then
    if [[ $kind == jj ]]; then
      if _prompt_worker_jj "$root"; then
        payload+="VCS_ROOT	$root"$'\0'
        payload+="VCS_KEY	$jj_key"$'\0'
        payload+="VCS_VAL	$REPLY"$'\0'
      fi
    elif [[ $kind == git ]]; then
      if _prompt_worker_git "$root"; then
        payload+="VCS_ROOT	$root"$'\0'
        payload+="VCS_VAL	$REPLY"$'\0'
      fi
    fi
  fi

  if (( need_mem )); then
    local _worker_mem_total=""
    _prompt_worker_mem "$mem_total"
    [[ -n $_worker_mem_total ]] && payload+="MEM_TOTAL	$_worker_mem_total"$'\0'
    payload+="MEM	$REPLY"$'\0'
  fi

  if (( need_batt )); then
    _prompt_worker_batt
    payload+="BATT	$REPLY"$'\0'
  fi

  # Write entire response in one call so the zle -F callback reads it cleanly.
  print -rn -- "$payload"
}

#
# === Prompt Assembly (Zero-Fork) ===
#

_prompt_mode_key() {
  local km=${KEYMAP:-main}
  local reg=${REGION_ACTIVE:-0}
  local ov=0
  [[ ${ZLE_STATE-} == *overwrite* ]] && ov=1
  REPLY="${km}:${reg}:${ov}:${_prompt_failed}"
}

_prompt_update_char() {
  emulate -L zsh
  local km=${KEYMAP:-main}
  local -i reg=${REGION_ACTIVE:-0}

  if [[ $km == vicmd ]]; then
    if (( reg > 0 )); then
      _p_char_seg='%B%F{yellow}❮%f%b '
    else
      _p_char_seg='%B%F{green}❮%f%b '
    fi
  elif [[ $km == replace || ${ZLE_STATE-} == *overwrite* ]]; then
    _p_char_seg='%B%F{magenta}❮%f%b '
  elif (( _prompt_failed )); then
    _p_char_seg='%B%F{red}❯%f%b '
  else
    _p_char_seg='%B%F{green}❯%f%b '
  fi
}

_prompt_build_left() {
  _p_left="${_p_jobs_seg}${_p_status_seg}${_p_char_seg}"
}

_prompt_build_right() {
  local nest_seg=""
  (( SHLVL > 1 )) && nest_seg='🪺 '
  _p_right="${nest_seg}${_p_dir_seg}${_p_vcs_seg}${_p_mem_seg}${_p_batt_seg}${_p_dur_seg}at %B%F{yellow}%T%f%b"
}

_prompt_update_dir() {
  emulate -L zsh
  (( $+functions[format_path] )) || source "$DOTFILES/shell/format-path.sh"
  local REPLY=""
  format_path --color=zsh "$PWD"
  if [[ -n ${SSH_CONNECTION-}${SSH_TTY-} ]]; then
    _p_dir_seg="%B%F{yellow}%n@%m%f%b:${REPLY} "
  elif [[ $USER == root ]]; then
    _p_dir_seg="%B%F{red}%n%f%b:${REPLY} "
  else
    _p_dir_seg="${REPLY} "
  fi
}

#
# === Async Orchestration (zle -F) ===
#

_prompt_async_cancel() {
  _prompt_async_pending=0
  if [[ -n $_prompt_async_fd ]]; then
    zle -F "$_prompt_async_fd" 2>/dev/null
    # Redirections on exec persist in the shell. Close only the worker fd.
    exec {_prompt_async_fd}<&-
    _prompt_async_fd=""
  fi
}

_prompt_async_cb() {
  emulate -L zsh
  local fd=$1 REPLY=""
  local rec key val
  local gen="" vcs_root="" vcs_key="" vcs_val=""
  local -i has_vcs=0 has_mem=0 has_batt=0
  local mem_val="" batt_val=""

  while IFS= read -r -d '' -u "$fd" rec; do
    [[ $rec == *$'\t'* ]] || continue
    key=${rec%%$'\t'*}
    val=${rec#*$'\t'}
    case $key in
      GEN)       gen=$val ;;
      VCS_ROOT)  vcs_root=$val; has_vcs=1 ;;
      VCS_KEY)   vcs_key=$val ;;
      VCS_VAL)   vcs_val=$val ;;
      MEM)       mem_val=$val; has_mem=1 ;;
      MEM_TOTAL) _prompt_mem_total=$val ;;
      BATT)      batt_val=$val; has_batt=1 ;;
    esac
  done

  zle -F "$fd" 2>/dev/null
  exec {fd}<&-
  [[ $_prompt_async_fd == "$fd" ]] && _prompt_async_fd=""

  if [[ $gen == "$_prompt_async_gen" ]]; then
    if (( has_vcs )); then
      _prompt_vcs_cache[$vcs_root]=$vcs_val
      [[ -n $vcs_key ]] && _prompt_jj_key_cache[$vcs_root]=$vcs_key
      if [[ $vcs_root == "$_prompt_cur_root" ]]; then
        _p_vcs_seg=$vcs_val
      fi
    fi

    if (( has_mem )); then
      _p_mem_seg=$mem_val
      _prompt_mem_ts=$EPOCHREALTIME
    fi

    if (( has_batt )); then
      _p_batt_seg=$batt_val
      _prompt_batt_ts=$EPOCHREALTIME
    fi

    local old_right=$_p_right
    _prompt_build_right
    if [[ $_p_right != "$old_right" ]] && zle; then
      zle reset-prompt
    fi
  fi

  # Coalesce any refreshes requested while this worker was in flight into one
  # follow-up scan so at most one worker runs at a time.
  if (( _prompt_async_pending )); then
    _prompt_async_pending=0
    _prompt_async_maybe
  fi
}

_prompt_refresh_vcs_state() {
  emulate -L zsh
  local -a reply=()
  if _prompt_vcs_root "$PWD"; then
    _prompt_cur_kind=$reply[1]
    _prompt_cur_root=$reply[2]
    # Keep cached value for this repo so the prompt never flickers.
    if (( ${+_prompt_vcs_cache[$_prompt_cur_root]} )); then
      _p_vcs_seg=${_prompt_vcs_cache[$_prompt_cur_root]}
    else
      _p_vcs_seg=""
    fi
  else
    _prompt_cur_kind=""
    _prompt_cur_root=""
    _p_vcs_seg=""
  fi
}

_prompt_async_maybe() {
  emulate -L zsh
  local -i need_vcs=0 need_mem=0 need_batt=0
  local jj_key=""

  if [[ $_prompt_cur_kind == jj ]]; then
    local REPLY=""
    if _prompt_jj_key "$_prompt_cur_root"; then
      jj_key=$REPLY
      if [[ $jj_key != "${_prompt_jj_key_cache[$_prompt_cur_root]-}" ]] \
          || (( ! ${+_prompt_vcs_cache[$_prompt_cur_root]} )); then
        need_vcs=1
      fi
    else
      need_vcs=1
    fi
  elif [[ $_prompt_cur_kind == git ]]; then
    # Plain git working-tree edits don't touch .git/*, so refresh async while
    # keeping the cached string displayed.
    need_vcs=1
  fi

  if (( _prompt_mem_ts == 0 || EPOCHREALTIME - _prompt_mem_ts >= _prompt_mem_ttl )); then
    need_mem=1
  fi
  if [[ $OSTYPE == darwin* ]] && \
      (( _prompt_batt_ts == 0 || EPOCHREALTIME - _prompt_batt_ts >= _prompt_batt_ttl )); then
    need_batt=1
  fi

  (( need_vcs || need_mem || need_batt )) || return 0

  # Keep at most one background worker in flight; schedule one follow-up if
  # another refresh is needed while the current worker is still running.
  if [[ -n $_prompt_async_fd ]]; then
    _prompt_async_pending=1
    return 0
  fi

  (( _prompt_async_gen++ ))

  local fd
  exec {fd}< <(
    _prompt_async_worker \
      "$_prompt_async_gen" \
      "$need_vcs" "$_prompt_cur_kind" "$_prompt_cur_root" "$jj_key" \
      "$need_mem" "$_prompt_mem_total" "$need_batt"
  )
  if ! zle -F "$fd" _prompt_async_cb 2>/dev/null; then
    exec {fd}<&-
    return 0
  fi
  _prompt_async_fd=$fd
}

#
# === Zsh & ZLE Hooks ===
#

_prompt_preexec() {
  (( _prompt_marks )) && print -n '\e]133;C\a'
  _prompt_cmd_ran=1
  _prompt_cmd_start=$EPOCHREALTIME
}

_prompt_precmd() {
  # MUST capture both $? and $pipestatus in one simple assignment before any
  # command (even `local` or `emulate`) runs and resets them.
  _prompt_raw_status=$? _prompt_raw_pipestatus=(${pipestatus[@]})

  emulate -L zsh
  local REPLY=""
  local -i last_status=$_prompt_raw_status
  local -a pipe_statuses=("${_prompt_raw_pipestatus[@]}")

  (( _prompt_marks && _prompt_cmd_ran )) \
    && print -n "\e]133;D;${last_status}\a"

  # Jobs
  local -i njobs=${#jobstates}
  if (( njobs >= 2 )); then
    _p_jobs_seg="%B%F{blue}⚙${njobs}%f%b "
  elif (( njobs == 1 )); then
    _p_jobs_seg="%B%F{blue}⚙%f%b "
  else
    _p_jobs_seg=""
  fi

  # Exit status / pipestatus and command duration (only when a command ran).
  # Only inspect $pipestatus when its last element matches $?; otherwise the
  # command was negated (`! cmd`) or did not update $pipestatus (e.g. `x=1`),
  # so $? is authoritative.
  _prompt_failed=0
  _p_status_seg=""
  _p_dur_seg=""

  if (( _prompt_cmd_ran )); then
    if (( ${#pipe_statuses} > 1 && last_status == pipe_statuses[-1] )); then
      local -i s
      for s in "${pipe_statuses[@]}"; do
        if (( s != 0 )); then
          _prompt_failed=1
          break
        fi
      done
      if (( _prompt_failed )); then
        _p_status_seg="%B%F{red}${(j:|:)pipe_statuses}%f%b "
      fi
    elif (( last_status != 0 )); then
      _prompt_failed=1
      _p_status_seg="%B%F{red}${last_status}%f%b "
    fi

    if (( ${+_prompt_cmd_start} )); then
      local -F elapsed=$(( EPOCHREALTIME - _prompt_cmd_start ))
      if (( elapsed >= 2.0 )); then
        local -i secs=$(( elapsed ))
        _prompt_format_duration "$secs"
        _p_dur_seg="took %B%F{yellow}${REPLY}%f%b "
      fi
      unset _prompt_cmd_start
    fi
    _prompt_cmd_ran=0
  fi

  # Default keymap at prompt start is insert mode
  local KEYMAP=main REGION_ACTIVE=0 ZLE_STATE=""
  _prompt_update_char
  _prompt_mode_key
  _prompt_last_mode=$REPLY
  _prompt_build_left

  _prompt_update_dir
  _prompt_refresh_vcs_state
  _prompt_build_right
  _prompt_async_maybe
}

_prompt_chpwd() {
  emulate -L zsh
  _prompt_update_dir
  _prompt_refresh_vcs_state
  # When cd happens inside a ZLE widget (e.g. fzf Alt+C), precmd won't run
  # until Enter, so refresh the prompt right away.
  if zle; then
    _prompt_build_right
    _prompt_async_maybe
    zle reset-prompt
  fi
}

_prompt_zle_refresh() {
  emulate -L zsh
  local REPLY=""
  _prompt_mode_key
  [[ $REPLY == "$_prompt_last_mode" ]] && return 0
  _prompt_last_mode=$REPLY
  _prompt_update_char
  _prompt_build_left
  zle reset-prompt
}

_prompt_cleanup() {
  _prompt_async_cancel
}

#
# === Setup ===
#

setopt prompt_subst

# Prepend _prompt_precmd so it captures $? / $pipestatus first (and stays ahead
# of Kitty's _ksi_precmd which wants to run last).
typeset -ga precmd_functions
precmd_functions=(_prompt_precmd ${precmd_functions:#_prompt_precmd})

add-zsh-hook preexec _prompt_preexec
add-zsh-hook chpwd _prompt_chpwd
add-zsh-hook zshexit _prompt_cleanup

if [[ -o interactive ]]; then
  zmodload zsh/zle 2>/dev/null
  add-zle-hook-widget line-init _prompt_zle_refresh
  add-zle-hook-widget keymap-select _prompt_zle_refresh
  add-zle-hook-widget line-pre-redraw _prompt_zle_refresh
fi

# Keep PROMPT and PROMPT2 constant so OSC 133 marks survive redraws.
PROMPT='${_p_left}'
if [[ $TERM == (xterm-kitty|xterm-rex) ]]; then
  # Tag RPROMPT with an invisible underline color (underline stays off) so
  # kitty's scrollback_no_rprompt.py kitten and rex.symconfig/scrollback.lua can
  # strip it cleanly.
  RPROMPT=$'%{\e[58:2:1:2:3m%}${_p_right}%{\e[59m%}'
else
  RPROMPT='${_p_right}'
fi
PROMPT2='%F{8}∙%f '

# OSC 133 marks tell the terminal where prompts (A), typed commands (B) and
# output (C to D, with the exit status) start, e.g. for cmd+up/cmd+down in Rex.
# kitty's shell integration adds its own, and Rex has none. _ksi_fd tells them
# apart because, unlike KITTY_SHELL_INTEGRATION, it's still set on hot reload.
# https://gitlab.freedesktop.org/Per_Bothner/specifications/blob/master/proposals/semantic-prompts.md
typeset -gi _prompt_marks=$(( ! ${+_ksi_fd} ))
if (( _prompt_marks )); then
  PROMPT=$'%{\e]133;A\a%}'$PROMPT$'%{\e]133;B\a%}'
  PROMPT2=$'%{\e]133;A;k=s\a%}'$PROMPT2$'%{\e]133;B\a%}'
fi

#
# === Hot Reload ===
#

typeset -g _prompt_src=${${(%):-%x}:A}

# Sets REPLY to a fingerprint of this file and shell/format-path.sh. Editors
# that save by renaming change the inode; others change the mtime or size.
_prompt_src_key() {
  emulate -L zsh
  local -A st
  local f
  REPLY=""
  for f in $_prompt_src $DOTFILES/shell/format-path.sh; do
    zstat -H st -- $f 2>/dev/null && REPLY+="$st[inode].$st[mtime].$st[size] "
  done
}
() { local REPLY; _prompt_src_key; typeset -g _prompt_src_loaded=$REPLY }

# Reloads this file when it changes. Runs first in preexec, after Enter and
# before the command, so the new code is in place before any per-command state
# (start time, exit status) exists. zsh runs a snapshot of preexec_functions
# and looks each name up when calling it, so the rest of this pass runs the
# new definitions and silently skips removed ones. No `emulate -L` here: its
# local_options would undo the options this file sets.
prompt_hot_reload() {
  local REPLY
  _prompt_src_key
  [[ $REPLY == "$_prompt_src_loaded" ]] && return 0
  # Keep running the current version rather than load a broken file (say, a
  # half-saved one); zsh -n prints the error, once per change.
  if ! zsh -fn -- $_prompt_src; then
    print -u2 "prompt.zsh not reloaded: fix the syntax error above"
    _prompt_src_loaded=$REPLY
    return 0
  fi
  source $DOTFILES/shell/format-path.sh
  source $_prompt_src
}
typeset -ga preexec_functions
preexec_functions=(prompt_hot_reload ${preexec_functions:#prompt_hot_reload})
