# Configuration and syntax-highlighting merge for zsh-history-substring-search.
# Sourced by zsh/zshrc.symdot immediately after the plugin.

# Subtle Solarized base02 (Neovim CursorLine) background + bold for matches,
# and no extra highlight when nothing matches.
# The wrapper below merges zsh-syntax-highlighting's foreground/styles into
# found matches so they keep their syntax color instead of resetting fg.
HISTORY_SUBSTRING_SEARCH_HIGHLIGHT_FOUND='bg=0,bold'
HISTORY_SUBSTRING_SEARCH_HIGHLIGHT_NOT_FOUND=''

# zsh's region_highlight replaces (rather than merges) attributes when regions
# overlap. Combine each history-substring-search span with whatever
# zsh-syntax-highlighting styled underneath before zle -R draws the line.
_hss_merge_syntax_highlight() {
  emulate -L zsh
  setopt extendedglob

  local -a base=() overlay=() merged=()
  local entry oentry bentry rest memo
  for entry in "${region_highlight[@]}"; do
    if [[ $entry == *" memo=history-substring-search" ]]; then
      overlay+=("$entry")
    else
      base+=("$entry")
    fi
  done
  (( $#overlay )) || return 0

  local ms me ospec bs be bspec winning part joined
  local -a pts=() kept=()
  local -i i a b has_fg has_bg
  for oentry in "${overlay[@]}"; do
    memo=${oentry#* memo=}
    rest=${oentry% memo=*}
    ms=${rest%% *}
    rest=${rest#* }
    me=${rest%% *}
    ospec=${rest#* }
    [[ $ms == <-> && $me == <-> ]] || { merged+=("$oentry"); continue; }

    has_fg=0
    has_bg=0
    [[ ,$ospec, == *,fg=* ]] && has_fg=1
    [[ ,$ospec, == *,bg=* ]] && has_bg=1

    # Split [ms, me) at every overlapping base-region boundary so a match
    # spanning multiple tokens preserves each token's own syntax color.
    pts=($ms $me)
    for bentry in "${base[@]}"; do
      rest=${bentry% memo=*}
      bs=${rest%% *}
      rest=${rest#* }
      be=${rest%% *}
      [[ $bs == <-> && $be == <-> ]] || continue
      (( bs > ms && bs < me )) && pts+=($bs)
      (( be > ms && be < me )) && pts+=($be)
    done
    pts=(${(nu)pts})

    for (( i = 1; i < $#pts; i++ )); do
      a=${pts[i]}
      b=${pts[i+1]}
      winning=""
      for bentry in "${base[@]}"; do
        rest=${bentry% memo=*}
        bs=${rest%% *}
        rest=${rest#* }
        be=${rest%% *}
        bspec=${rest#* }
        [[ $bs == <-> && $be == <-> ]] || continue
        (( bs <= a && b <= be )) && winning=$bspec
      done

      kept=()
      for part in ${(s:,:)winning}; do
        [[ -z $part || $part == none ]] && continue
        (( has_fg )) && [[ $part == fg=* ]] && continue
        (( has_bg )) && [[ $part == bg=* ]] && continue
        [[ ,$ospec, == *,$part,* ]] && continue
        kept+=("$part")
      done
      joined=${(j:,:)kept}
      merged+=("$a $b ${joined:+$joined,}$ospec,memo=$memo")
    done
  done

  region_highlight=("${base[@]}" "${merged[@]}")
}

if (( $+functions[_history-substring-search-end] )) \
  && (( ! $+functions[_orig_history_substring_search_end] )); then
  functions[_orig_history_substring_search_end]=$functions[_history-substring-search-end]
  _history-substring-search-end() {
    zle() {
      [[ $1 == -R ]] && _hss_merge_syntax_highlight
      builtin zle "$@"
    }
    {
      _orig_history_substring_search_end "$@"
    } always {
      unfunction zle
    }
  }
fi
