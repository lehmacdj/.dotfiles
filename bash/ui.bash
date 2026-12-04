#!/usr/bin/env bash
# Native bash prompt fallback mirroring the zsh prompt layout (two-line, since
# bash has no RPROMPT) without async VCS logic.

# shellcheck source=../shell/format-path.sh
declare -F format_path >/dev/null 2>&1 || source "$DOTFILES/shell/format-path.sh"

_bash_prompt_update() {
  local -a pipe_statuses=("${PIPESTATUS[@]}")
  local last_status="${pipe_statuses[${#pipe_statuses[@]}-1]}"

  local failed=0 s
  for s in "${pipe_statuses[@]}"; do
    if (( s != 0 )); then
      failed=1
      break
    fi
  done

  local c_reset=$'\\[\033[0m\\]'
  local c_bold_blue=$'\\[\033[1;34m\\]'
  local c_bold_red=$'\\[\033[1;31m\\]'
  local c_bold_green=$'\\[\033[1;32m\\]'
  local c_bold_yellow=$'\\[\033[1;33m\\]'

  # Jobs
  local jobs_seg=""
  local -a job_pids=()
  local pid
  while IFS= read -r pid; do
    [[ -n "$pid" ]] && job_pids+=("$pid")
  done < <(jobs -p)
  local njobs=${#job_pids[@]}
  if (( njobs >= 2 )); then
    jobs_seg="${c_bold_blue}⚙${njobs}${c_reset} "
  elif (( njobs == 1 )); then
    jobs_seg="${c_bold_blue}⚙${c_reset} "
  fi

  # Nested shell indicator
  local nest_seg=""
  if (( SHLVL > 1 )); then
    nest_seg="🪺 "
  fi

  # Path (with user@host: prefix on SSH, root: when root)
  local REPLY=""
  format_path --color=bash "$PWD"
  local dir_seg="$REPLY"
  if [[ -n "${SSH_CONNECTION-}${SSH_TTY-}" ]]; then
    dir_seg="${c_bold_yellow}\\u@\\h${c_reset}:${dir_seg}"
  elif [[ "${USER-}" == "root" ]]; then
    dir_seg="${c_bold_red}\\u${c_reset}:${dir_seg}"
  fi

  # Exit status / pipestatus
  local status_seg=""
  if (( failed )); then
    if (( ${#pipe_statuses[@]} > 1 )); then
      local IFS='|'
      status_seg="${c_bold_red}${pipe_statuses[*]}${c_reset} "
    else
      status_seg="${c_bold_red}${last_status}${c_reset} "
    fi
  fi

  # Prompt character
  local char_seg
  if (( failed )); then
    char_seg="${c_bold_red}❯${c_reset} "
  else
    char_seg="${c_bold_green}❯${c_reset} "
  fi

  local time_seg="at ${c_bold_yellow}\\A${c_reset}"

  PS1="${jobs_seg}${nest_seg}${dir_seg} ${time_seg}\n${status_seg}${char_seg}"
}

PS2=$'\\[\033[90m\\]∙\\[\033[0m\\] '

function put_pwd_in_titles() {
  # Put the string "/full/directory/path" in the title bar:
  set_window_title "$PWD"

  # Put the parentdir/currentdir in the tab
  set_tab_title "$(echo -n "$PWD" | sed 's|.*/\([^/]*/[^/]\)|\1|')"
}

# PROMPT_COMMAND runs just before displaying the prompt; _bash_prompt_update
# must run first so it captures PIPESTATUS before anything else runs.
if [[ -z "${PROMPT_COMMAND-}" ]]; then
  PROMPT_COMMAND="_bash_prompt_update; put_pwd_in_titles"
else
  PROMPT_COMMAND="_bash_prompt_update; put_pwd_in_titles; $PROMPT_COMMAND"
fi
