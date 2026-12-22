# Automatically enter directories without using cd
setopt auto_cd
# Allow comments even in interactive shells
setopt interactive_comments
# Allow completion from within a word/phrase
setopt complete_in_word
# When completing from the middle of a word, move the cursor to the end of the word
setopt always_to_end
# Enable expansion of lots of things at the prompt
setopt prompt_subst
# Don't confusingly interpret escape sequences in echo commands
setopt BSD_ECHO
# Get rid of beeping
unsetopt beep
# extended globbing
setopt extended_glob
# magic stuff to make urls get quoted automatically and not trigger extended_glob
# recommendation from PL/prolog Alex from Simspacers discord
autoload -Uz bracketed-paste-url-magic
zle -N bracketed-paste bracketed-paste-url-magic

# HISTORY
# Share history between zsh sessions (reading history file every time)
# this implies inc_append_history and shouldn't be set together with it
# apparently
setopt share_history
# Include more information about when the command was executed, etc
setopt extended_history
# Do not write events to history that are duplicates of previous events
setopt hist_ignore_dups
# Remove extra blanks from each command line being added to history
setopt hist_reduce_blanks
# Use fcntl locking when writing history; safer with concurrent shells
setopt hist_fcntl_lock
HISTSIZE=10000000
SAVEHIST=10000000
HISTFILE="${XDG_STATE_HOME:-$HOME/.local/state}/zsh/history"
# zsh doesn't create the directory, and silently saves no history without it
[[ -d ${HISTFILE:h} ]] || mkdir -p "${HISTFILE:h}"
HISTORY_IGNORE="(ls|ll|bg|fg)"
# this causes HISTORY_IGNORE to be applied whenever writing
# thus adding to history ignore can delete entires that were previously saved
# https://unix.stackexchange.com/questions/562722/ignore-history-when-using-zsh
function zshaddhistory {
    emulate -L zsh
    setopt extendedglob
    [[ $1 != ${~HISTORY_IGNORE} ]]
}

# autoload plugins
autoload -U zmv
