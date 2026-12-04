# prompt
if command -v starship >/dev/null 2>&1; then
  ss_dir="$DOTFILES/starship"
  [[ "$ss_dir/template.starship.toml" -nt "$ss_dir/right_prompt.starship.toml" ]] \
    || [[ "$ss_dir/build-starship.sh" -nt "$ss_dir/right_prompt.starship.toml" ]] \
    && "$ss_dir/build-starship.sh"
  export STARSHIP_CONFIG="$ss_dir/right_prompt.starship.toml"
  source <(starship init zsh)
else
  export PROMPT="%~> "
fi
# source "$DOTFILES/zsh/prompt.zsh" # this is still a work in progress

# Opt out of kitty's built-in title hooks so we control idle and preexec titles
# (including resolving `fg` / `%jobspec` to the foregrounded command).
if [[ -n "${KITTY_SHELL_INTEGRATION-}" ]] \
  && [[ "$KITTY_SHELL_INTEGRATION" != *no-title* ]]; then
  KITTY_SHELL_INTEGRATION="$KITTY_SHELL_INTEGRATION no-title"
fi

_term_title_prefix=""
if [[ -z "${KITTY_PID-}" ]] \
  && [[ -n "${SSH_TTY-}${SSH2_TTY-}${SSH_CONNECTION-}${KITTY_WINDOW_ID-}" ]]; then
  _term_title_prefix="${HOST%%.*}: "
fi

_set_term_title() {
  local title="${_term_title_prefix}${(V)1}"
  if (( $+_ksi_fd )); then
    builtin print -rnu $_ksi_fd -- $'\e]2;'"${title}"$'\a'
  elif [[ -t 1 ]]; then
    builtin print -rn -- $'\e]2;'"${title}"$'\a'
  fi
}

_format_title_segments() {
  local max=$1
  shift
  if (( $# <= max )); then
    REPLY="${(j:/:)@}"
  else
    REPLY="…/${(j:/:)@[-$max,-1]}"
  fi
}

# Format a path for the terminal title.
# Parallel implementations exist in nvim.symconfig/lua/my/title.lua (vim title)
# and bin/format-path (prompts/statuslines) - consider unifying in the future.
_format_title_path() {
  emulate -L zsh
  local p="${1:-$PWD}"
  local home="$HOME"

  # Special case for wiki (resolve symlinks so ~/wiki -> iCloud wiki matches)
  local real="${p:A}" home_real="${home:A}"
  if [[ "$real" == "$home_real"/* ]]; then
    local -a real_home_segs=(${(s:/:)${real#"$home_real"/}})
    if [[ "${real_home_segs[4]-}" == "wiki" ]]; then
      REPLY="📝 wiki ✨"
      return 0
    fi
  fi

  # Find nearest VCS root (.git or .jj; -e handles worktree/submodule .git files)
  local dir="$p" vcs_root=""
  while [[ "$dir" != "/" && -n "$dir" ]]; do
    if [[ -e "$dir/.git" || -e "$dir/.jj" ]]; then
      vcs_root="$dir"
      break
    fi
    dir="${dir:h}"
  done

  if [[ -n "$vcs_root" ]]; then
    local repo_dir="${vcs_root:t}"
    local prefix="…/"
    [[ "${vcs_root:h}" == "$home" ]] && prefix="~/"
    local subpath="${p#"$vcs_root"}"
    subpath="${subpath#/}"
    if [[ -n "$subpath" ]]; then
      local -a repo_segs=(${(s:/:)subpath})
      _format_title_segments 3 "${repo_segs[@]}"
      REPLY="${prefix}${repo_dir}▶︎${REPLY}"
    else
      REPLY="${prefix}${repo_dir}"
    fi
    return 0
  fi

  # Home-relative if <= 4 segments under $HOME
  if [[ "$p" == "$home" ]]; then
    REPLY="~"
    return 0
  elif [[ "$p" == "$home"/* ]]; then
    local home_sub="${p#"$home"/}"
    local -a home_segs=(${(s:/:)home_sub})
    if (( ${#home_segs} <= 4 )); then
      REPLY="~/${home_sub}"
      return 0
    fi
  fi

  # Absolute path if <= 4 segments, otherwise ellipsis + last 4 segments
  if [[ "$p" == "/" ]]; then
    REPLY="/"
    return 0
  fi
  local -a abs_segs=(${(s:/:)p})
  if (( ${#abs_segs} <= 4 )); then
    REPLY="/${(j:/:)abs_segs}"
  else
    _format_title_segments 4 "${abs_segs[@]}"
  fi
}

# Resolve `fg [jobspec]` or bare `%jobspec` to the target job's command line
_resolve_fg_job() {
  emulate -L zsh
  setopt interactive_comments
  zmodload -F zsh/parameter p:jobstates p:jobtexts 2>/dev/null || return 1

  local -a words=(${(Z+C+)1})
  (( ${#words} )) || return 1

  if [[ ${words[1]} == builtin ]]; then
    shift words
    (( ${#words} )) || return 1
  fi

  local spec
  if [[ ${words[1]} == fg ]]; then
    shift words
    [[ ${words[1]-} == -- ]] && shift words
    (( ${#words} <= 1 )) || return 1
    spec=${words[1]:-%+}
  elif [[ ${words[1]} == %* && ${#words} -eq 1 ]]; then
    spec=${words[1]}
  else
    return 1
  fi

  spec=${(Q)spec}
  local raw=${spec#%}
  local job_id="" k v
  local -a matches=()

  case "$raw" in
    ""|"+"|"%")
      job_id=${(k)jobstates[(R)*:+:*]}
      ;;
    "-")
      job_id=${(k)jobstates[(R)*:-:*]}
      ;;
    <->)
      (( ${+jobtexts[$raw]} )) && job_id=$raw
      ;;
    \?*)
      local needle=${raw#\?}
      for k v in ${(kv)jobtexts}; do
        [[ $v == *"$needle"* ]] && matches+=($k)
      done
      (( ${#matches} == 1 )) && job_id=${matches[1]}
      ;;
    *)
      for k v in ${(kv)jobtexts}; do
        [[ $v == "$raw"* ]] && matches+=($k)
      done
      (( ${#matches} == 1 )) && job_id=${matches[1]}
      ;;
  esac

  [[ -n $job_id && -n ${jobtexts[$job_id]-} ]] || return 1
  REPLY=${jobtexts[$job_id]}
}

_term_title_precmd() {
  local REPLY
  _format_title_path "$PWD"
  _set_term_title "$REPLY"
}

_term_title_preexec() {
  local title="$1" REPLY
  if _resolve_fg_job "$1"; then
    title="$REPLY"
  fi
  _set_term_title "$title"
}

typeset -ga precmd_functions preexec_functions
(( ${precmd_functions[(I)_term_title_precmd]} )) \
  || precmd_functions+=(_term_title_precmd)
(( ${preexec_functions[(I)_term_title_preexec]} )) \
  || preexec_functions+=(_term_title_preexec)

# configure the style of the completion prompts
# - reference: https://thevaluable.dev/zsh-completion-guide-examples/
# - this MUST happen before compinit is called, otherwise it is ignored

# nicer colorful completion list items
zmodload -i zsh/complist

# Enable completion caching, use rehash to clear
zstyle ':completion::complete:*' use-cache on
zstyle ':completion::complete:*' cache-path ~/.zsh/cache/$HOST

# Fallback to built in ls colors
zstyle ':completion:*' list-colors ''

# Make the list prompt friendly
zstyle ':completion:*' list-prompt '%SAt %p: Hit TAB for more, or the character to insert%s'

# Make the selection prompt friendly when there are a lot of choices
zstyle ':completion:*' select-prompt '%SScrolling active: current selection at %p%s'

# Add simple colors to kill
zstyle ':completion:*:*:kill:*:processes' list-colors '=(#b) #([0-9]#) ([0-9a-z-]#)*=01;34=0=01'

# list of completers to use
zstyle ':completion:*::::' completer _expand _complete _ignored _approximate _correct

zstyle ':completion:*' menu select=1 _complete _ignored _approximate

# match uppercase from lowercase
zstyle ':completion:*' matcher-list 'm:{a-z}={A-Z}'

# offer indexes before parameters in subscripts
zstyle ':completion:*:*:-subscript-:*' tag-order indexes parameters

# formatting and messages
zstyle ':completion:*' verbose yes
zstyle ':completion:*:descriptions' format '%B%d%b'
zstyle ':completion:*:messages' format '%d'
zstyle ':completion:*:warnings' format 'No matches for: %d'
zstyle ':completion:*:corrections' format '%B%d (errors: %e)%b'
zstyle ':completion:*' group-name ''

# ignore completion functions (until the _ignored completer)
zstyle ':completion:*:functions' ignored-patterns '_*'
zstyle ':completion:*:scp:*' tag-order files users 'hosts:-host hosts:-domain:domain hosts:-ipaddr"IP\ Address *'
zstyle ':completion:*:scp:*' group-order files all-files users hosts-domain hosts-host hosts-ipaddr
zstyle ':completion:*:ssh:*' tag-order users 'hosts:-host hosts:-domain:domain hosts:-ipaddr"IP\ Address *'
zstyle ':completion:*:ssh:*' group-order hosts-domain hosts-host users hosts-ipaddr
zstyle '*' single-ignored show
