#!/usr/bin/env bash
# We use nonconstant sources intentionally in this file
# shellcheck disable=1090
# Some source files might not exist if their respective tools aren't installed
# shellcheck disable=1091

# System name (zero forks via $OSTYPE; falls back to uname if unset)
case "${OSTYPE-}" in
    darwin*) export DARWIN=1 ;;
    linux*)  export LINUX=1 ;;
    *)
        case "$(uname)" in
            Darwin) export DARWIN=1 ;;
            Linux)  export LINUX=1 ;;
        esac
        ;;
esac

if [ -n "$ZSH_VERSION" ]; then
    shell_string="zsh"
    # Deduplicate PATH/MANPATH/FPATH natively in zsh (avoids consolidate-path forks)
    # shellcheck disable=SC2034
    typeset -U path manpath fpath
    zmodload -F zsh/stat b:zstat 2>/dev/null
elif [ -n "$BASH_VERSION" ]; then
    shell_string="bash"
else
    shell_string="unknown"
fi

export DOTFILES_CACHE="$HOME/.cache/dotfiles"
[ -d "$DOTFILES_CACHE" ] || mkdir -p "$DOTFILES_CACHE"

# Source cached output of a tool's shell-init command, regenerating when the
# tool binary changes (resolved path + inode/mtime in zsh, -nt in bash).
_dotfiles_source_cached() {
    local cache="$DOTFILES_CACHE/$1" bin="$2"
    shift 2
    local fresh=0
    if [ -n "$ZSH_VERSION" ]; then
        local -A _st
        local _key="" _hdr=""
        if zstat -H _st -- "$bin" 2>/dev/null; then
            _key="# ${bin:A} ${_st[inode]}.${_st[mtime]}"
            if [ -f "$cache" ] && { IFS= read -r _hdr <"$cache"; } 2>/dev/null \
                && [ "$_hdr" = "$_key" ]; then
                fresh=1
            fi
        elif [ -f "$cache" ] && [ ! "$bin" -nt "$cache" ]; then
            fresh=1
        fi
        if [ "$fresh" -eq 0 ]; then
            [ -d "$DOTFILES_CACHE" ] || mkdir -p "$DOTFILES_CACHE"
            { printf '%s\n' "$_key"; "$@"; } >| "$cache.$$" \
                && mv -f "$cache.$$" "$cache"
        fi
    else
        if [ ! -f "$cache" ] || [ "$bin" -nt "$cache" ]; then
            [ -d "$DOTFILES_CACHE" ] || mkdir -p "$DOTFILES_CACHE"
            "$@" > "$cache.$$" && mv -f "$cache.$$" "$cache"
        fi
    fi
    [ -f "$cache" ] && source "$cache"
}

# Path configuration
cond_path_add () {
    [ -n "$1" ] || (echo "cond_path_add requires 1 argument"; exit 1)
    [ -d "$1" ] && PATH="$1:$PATH"
}

# Homebrew
if [ -x /opt/homebrew/bin/brew ]; then
    _dotfiles_source_cached "brew-shellenv.$shell_string" \
        /opt/homebrew/bin/brew \
        /opt/homebrew/bin/brew shellenv "$shell_string"
fi

# Private bin
cond_path_add "$HOME/bin"

# Dotfiles bin
cond_path_add "$DOTFILES/bin"

# Local bin
cond_path_add "$HOME/.local/bin"

# Git aliases bin
cond_path_add "$DOTFILES/git.symconfig/bin"

# Rust
[ -f "$HOME/.cargo/env" ] && source "$HOME/.cargo/env"

cond_path_add "$HOME/go/bin"

# OPAM configuration
source "/Users/devin/.opam/opam-init/init.$shell_string" >/dev/null 2>&1 || true

# Haskell
cond_path_add "$HOME/.ghcup/bin"
cond_path_add "$HOME/.cabal/bin"
cond_path_add "$HOME/.stack/bin"

# Lean
cond_path_add "$HOME/.elan/bin"

# Add python local --user bins to the path
if [ -d "$HOME"/Library/Python ]; then
    for p in "$HOME"/Library/Python/* ; do
        PATH="$p/bin:$PATH"
    done
fi

# Windows (WSL) things
[ -d /mnt/c/Windows ] || export WINDIR=/mnt/c/Windows
cond_path_add "/mnt/c/ProgramData/chocolatey/bin" # chocolatey installations
cond_path_add "/mnt/c/Windows/System32" # cmd.exe
cond_path_add "/mnt/c/Windows/System32/WindowsPowerShell/v1.0" # powershell.exe

# dotnet
cond_path_add "$HOME/.dotnet/tools"

# Nix setup
if [ -e /Users/devin/.nix-profile/etc/profile.d/nix.sh ]; then
    source /Users/devin/.nix-profile/etc/profile.d/nix.sh
fi

# setup rbenv
# add executables on rbenv path to the bin
cond_path_add "$HOME/.rbenv/bin"
_rbenv_bin=""
if [ -n "$ZSH_VERSION" ]; then
    _rbenv_bin="${commands[rbenv]-}"
else
    _rbenv_bin="$(command -v rbenv 2>/dev/null || true)"
fi
if [ -n "$_rbenv_bin" ]; then
    _dotfiles_source_cached "rbenv-init.$shell_string" \
        "$_rbenv_bin" \
        "$_rbenv_bin" init - --no-rehash "$shell_string"
fi
unset _rbenv_bin

# claude code
cond_path_add "$HOME/.claude/local"

if [ -z "$ZSH_VERSION" ]; then
    PATH="$(consolidate-path "$PATH")"
    MANPATH="$(consolidate-path "$MANPATH")"
fi
export PATH
export MANPATH

# setting up editor has to happen after path setting up because otherwise
# nvim isn't necessarily on the path yet

# Editor variables
if command -v nvim >/dev/null 2>&1; then
    EDITOR='nvim'
    VISUAL='nvim'
elif command -v vim >/dev/null 2>&1; then
    EDITOR='vim'
    VISUAL='vim'
else
    EDITOR='vi'
    VISUAL='vi'
fi
export EDITOR
export VISUAL

# XDG config goes in default location
export XDG_CONFIG_HOME="$HOME/.config"

# Use (n)vim for manpager if it is available
if test "$EDITOR" = 'nvim'; then
    export MANWIDTH=1000
    export MANPAGER="nvim +Man!"
fi

# fpath is a path for files containing function definitions; this includes
# completion functions for zsh, and it must be set before compinit is called
# (most likely by antigen).
cond_fpath_add () {
    [ -n "$1" ] || { echo "cond_fpath_add requires 1 argument"; exit 1; }
    [ -d "$1" ] && FPATH="$1:$FPATH"
}

cond_fpath_add "$HOME/.local/share/zsh-completions"
cond_fpath_add /usr/local/share/zsh-completions
cond_fpath_add "$HOMEBREW_PREFIX/share/zsh-completions"
cond_fpath_add "$HOME/src/beets/extra" # beets zsh completion script lives here
if [ -z "$ZSH_VERSION" ]; then
    FPATH="$(consolidate-path "$FPATH")"
fi
export FPATH

# Add completions to fpath for zsh
# openspec adds completions here, maybe useful to add completions for other
# things here too
if [ -n "$ZSH_VERSION" ]; then
    cond_fpath_add "$HOME/.zsh/completions"
fi
