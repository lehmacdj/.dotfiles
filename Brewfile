# This file is prioritized to include stuff that is necessary for setting up
# other stuff first and then less essential dependencies

# Minimal Applications
cask 'firefox'
cask '1password'

# Utilities
brew 'bash'
brew 'zsh'
brew 'fzf'
brew 'git'
brew 'jj'
brew 'tmux'
brew 'reattach-to-user-namespace' # used by tmux-osx.conf
brew 'rg'
brew 'fd'
brew 'jq'
brew 'wget'
brew 'tree'
brew 'coreutils'
brew 'neovim'
brew 'ssh-copy-id'
brew 'unar'
brew 'p7zip'
brew 'gh'
brew 'gitleaks' # secret scanning in the global pre-commit hook (git.symconfig)
brew 'ffmpeg'
brew 'librsvg' # needed for svg -> raster conversion with imagemagick
brew 'imagemagick'

# Fonts
cask 'font-hack-nerd-font'

# Media & Extra Applications
cask 'vlc'
tap 'gromgit/fuse'
cask 'macfuse'
brew 'gromgit/fuse/ifuse-mac'
cask 'mos'

# Linters and Languages
brew 'shellcheck'
brew 'python'
brew 'uv' # merge Codex preferences into an existing config
brew 'node'
brew 'tree-sitter-cli' # nvim-treesitter builds its parsers with it
brew 'openjdk@17' # runs TLA+'s tla2tools.jar

# These can also come from their own installers, which put them in the home
# directory. Skip the ones already there so that there is only one copy.
installed = ->(path) { File.exist?(File.expand_path(path)) }
brew 'ghcup' unless installed['~/.ghcup/bin/ghcup']
brew 'elan-init' unless installed['~/.elan/bin/elan'] # Lean and Lake

# Coding agents
cask 'claude-code' unless installed['~/.local/bin/claude']
cask 'antigravity-cli' unless installed['~/.local/bin/agy']
cask 'codex'
cask 'codexbar' # agents check usage limits with its `codexbar` command

# Completion
brew 'bash-completion'
brew 'zsh-completions'

# Quicklook -- make quicklook better / more useful
# only app extensions: macOS 15 dropped support for .qlgenerator plugins
cask 'qlmarkdown'
