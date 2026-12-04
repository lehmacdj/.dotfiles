# Make zsh start INSTANTLY with this one weird trick.
# Based on https://gist.github.com/romkatv/8b318a610dc302bdbe1487bb1847ad99,
# extended with optional right-prompt preview and DEC 2026 synchronized output
# to prevent flashing when replacing the loading prompt with the real prompt.
#
# Usage:
#   source "$DOTFILES/zsh/instant-zsh.zsh"
#   instant-zsh-pre left-prompt [right-prompt]
#   ... rest of ~/.zshrc ...
#   instant-zsh-post

# Sets REPLY to the terminal column width of a %-expanded prompt string.
function _instant-zsh-width() {
  emulate -L zsh
  local COLUMNS=1024
  local -i x=0 y=$#1 m
  if (( y )); then
    while (( ${${(%):-$1%$y(l.1.0)}[-1]} )); do
      x=y
      (( y *= 2 ))
    done
    while (( y > x + 1 )); do
      m=$(( x + (y - x) / 2 ))
      if (( ${${(%):-$1%$m(l.1.0)}[-1]} )); then x=m; else y=m; fi
    done
  fi
  REPLY=$x
}

# Prints the loading prompt (and optional right-aligned prompt) after percent
# expansion. The prompt is replaced in place once the real prompt is ready.
function instant-zsh-pre() {
  zmodload zsh/terminfo

  # Do nothing if terminal is lacking required capabilities.
  (( ${+terminfo[cuu]} && ${+terminfo[ed]} && ${+terminfo[sc]} && ${+terminfo[rc]} )) || return 0

  unsetopt localoptions prompt_cr prompt_sp

  () {
    emulate -L zsh

    # Emulate prompt_cr and prompt_sp.
    local eol_mark=${PROMPT_EOL_MARK-"%B%S%#%s%b"}
    local REPLY=0
    _instant-zsh-width "$eol_mark"
    local -i fill=$(( COLUMNS - REPLY ))

    # Compute optional right-prompt placement (matches ZLE's RPROMPT column).
    local rpart=""
    if (( $# >= 2 )) && [[ -n $2 ]]; then
      _instant-zsh-width "$1"
      local -i lw=$REPLY
      _instant-zsh-width "$2"
      local -i rw=$REPLY
      local -i rindent=${ZLE_RPROMPT_INDENT:-1}
      local -i gap=$(( COLUMNS - lw - rw - rindent ))
      if (( gap >= 1 && rw > 0 )); then
        rpart=$'\e['"${gap}C${(%)2}"$'\e['"$(( gap + rw ))D"
      fi
    fi

    # Wrap initial draw in DEC 2026 synchronized output so prompt_sp + cuu 10
    # never flashes on screen.
    print -rn -- $'\e[?2026h'
    print -r ${(%):-$eol_mark${(pl.$fill.. .)}$'\r'%b%k%f%E}$'\n\n\n\n\n\n\n\n\n'
    echoti cuu 10
    print -rn -- "${terminfo[sc]}${(%)1}${rpart}"$'\e[?2026l'

    _clear-loading-prompt() {
      unsetopt localoptions
      setopt prompt_cr prompt_sp
      () {
        emulate -L zsh
        # Begin synchronized output so the clear + ZLE's real prompt redraw
        # commit in a single frame with no blank-line flash. The one-shot
        # zle-line-init hook closes sync output right after ZLE draws the prompt.
        if [[ -o interactive ]] && zmodload zsh/zle 2>/dev/null; then
          autoload -Uz add-zle-hook-widget
          _instant-zsh-end-sync() {
            print -rn -- $'\e[?2026l'
            add-zle-hook-widget -d line-init _instant-zsh-end-sync
            unfunction _instant-zsh-end-sync
          }
          add-zle-hook-widget line-init _instant-zsh-end-sync
          print -rn -- $'\e[?2026h'
        fi
        # Clear the loading prompt. The real prompt is about to get printed.
        print -rn -- $terminfo[rc]$terminfo[sgr0]$terminfo[ed]
        unfunction _clear-loading-prompt
        precmd_functions=(${(@)precmd_functions:#_clear-loading-prompt})
      }
    }
    precmd_functions=($precmd_functions _clear-loading-prompt)
  } "$@"
}

# Must be called at the very bottom of ~/.zshrc. Must be paired with
# instant-zsh-pre.
function instant-zsh-post() {
  emulate -L zsh
  if (( ${+precmd_functions} && ${+precmd_functions[(I)_clear-loading-prompt]} )); then
    # Move _clear-loading-prompt to the end so that the loading prompt doesn't get
    # erased too soon. This assumes that the real prompt is set during the first
    # `precmd` or even earlier.
    precmd_functions=(${(@)precmd_functions:#_clear-loading-prompt} _clear-loading-prompt)
  fi
}
