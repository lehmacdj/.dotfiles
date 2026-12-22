# Use vi-mode
bindkey -v

# Ensure menuselect keymap exists before binding into it
zmodload -i zsh/complist

# S-tab to reverse scroll through completions
bindkey -M menuselect '[Z' reverse-menu-complete

# make backspace work
bindkey '^?' backward-delete-char

# invoke external editor
autoload -Uz edit-command-line
zle -N edit-command-line
bindkey -M viins '^f' edit-command-line
bindkey -M vicmd '^f' edit-command-line

# incremental search; instead we use fzf incremental search defined in:
# "$DOTFILES"/shell/fzf.sh -> ~/.fzf/shell/key-bindings.zsh
# bindkey -M viins '^r' history-incremental-search-backward
# bindkey -M vicmd '^r' history-incremental-search-backward

# search forward and backward for commands that contain what is already typed
# (widgets from zsh/plugins/zsh-history-substring-search, loaded by zshrc)
bindkey -M viins '^k' history-substring-search-up
bindkey -M vicmd '^k' history-substring-search-up
bindkey -M viins '^j' history-substring-search-down
bindkey -M vicmd '^j' history-substring-search-down

# go forward and backward in insert mode
bindkey -M viins '^n' down-history
bindkey -M viins '^p' up-history

# surround commands
autoload -Uz surround
zle -N delete-surround surround
zle -N add-surround surround
zle -N change-surround surround
bindkey -M vicmd cs change-surround
bindkey -M vicmd ds delete-surround
bindkey -M vicmd ys add-surround
bindkey -M visual S add-surround

# Thin bar cursor in insert mode, block in the other modes. kitty's shell
# integration does this by itself, but Rex's doesn't. It isn't limited to Rex so
# that it also works over ssh; in kitty it just repeats what kitty sends.
# Shapes (DECSCUSR): 0 is the terminal's default, 2 a steady block, 6 a steady bar.
_cursor_shape_update() {
  case ${KEYMAP-} in
    vicmd|visual|viopp) print -n '\e[2 q' ;;
    *) print -n '\e[6 q' ;;
  esac
}
# commands shouldn't inherit the prompt's cursor
_cursor_shape_reset() { print -n '\e[0 q' }
autoload -Uz add-zle-hook-widget
add-zle-hook-widget line-init _cursor_shape_update
add-zle-hook-widget keymap-select _cursor_shape_update
add-zle-hook-widget line-finish _cursor_shape_reset

# Make key timeout smaller so switch is faster
export KEYTIMEOUT=10
