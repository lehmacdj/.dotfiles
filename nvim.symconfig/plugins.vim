" Only sourced by Neovim, see init.vim

" setup command to make stuff in my#plugins#defer# easier to use
" gets the source location where Defer was called and passes it to the
" underlying function for better diagnostics
command -nargs=+ Defer try | throw 'sourceloc' | catch | call my#plugins#defer#Defer(v:throwpoint, <args>) | endtry
" Delete the :Defer command we just defined when we run the deferred things
Defer {-> execute('delcommand Defer')}

call plug#begin($VIMHOME.'/plugged')

" my plugins
if isdirectory($HOME.'/src/vim-magic-link-paste')
  Plug $HOME.'/src/vim-magic-link-paste'
else
  Plug 'lehmacdj/vim-magic-link-paste'
endif

" general purpose vanilla-like behavior
Plug 'tpope/vim-unimpaired' " many useful shortcuts
Plug 'tpope/vim-abolish' " find replace with variants + snake/camel/kebab case changing
Plug 'tpope/vim-repeat' " '.' repeat for custom plugin actions
Plug 'editorconfig/editorconfig-vim'
Plug 'tpope/vim-sleuth' " indent / shift-width config
Plug 'tpope/vim-surround' " actions to work on surrounding stuff
Plug 'wellle/targets.vim' " more text objects
Plug 'tommcdo/vim-exchange' " swap text between different locations
Plug 'tpope/vim-commentary' " comment / uncomment text
Plug 'junegunn/vim-easy-align'
nmap ga <Plug>(EasyAlign)
xmap ga <Plug>(EasyAlign)
Plug 'tpope/vim-eunuch' " unix utilities
Plug 'lambdalisue/suda.vim'
let g:suda_smart_edit = 1
Plug 'chrisbra/NrrwRgn'
Plug 'chrisbra/recover.vim'
Plug 'rafikdraoui/jj-diffconflicts'

" ui / colorschemes
Plug 'overcache/NeoSolarized'
Plug 'nvim-lualine/lualine.nvim'
Plug 'nvim-tree/nvim-web-devicons'
Defer 'require"nvim-web-devicons".setup{ default = true }'
Plug 'folke/lazydev.nvim'
Plug 'vhyrro/luarocks.nvim', { 'do': 'nvim -l build.lua' }
Defer 'require"luarocks-nvim".setup{ rocks = { "magick" } }'
Plug '3rd/image.nvim'

" git
Plug 'tpope/vim-fugitive'
Plug 'airblade/vim-gitgutter'
Plug 'knsh14/vim-github-link'
" gs is pretty much useless and nicely can mean `git stage`
nnoremap gs <Cmd>GitGutterStageHunk<CR>
xnoremap gs :GitGutterStageHunk<CR>
" if you squint, gb is like gp for `git preview` but the p is upside down
nnoremap gb <Cmd>GitGutterPreviewHunk<CR>

" ide plugins
Plug 'github/copilot.vim'
imap <C-.> <Plug>(copilot-suggest)
inoremap <M-.> <Esc>:Copilot panel<CR>
let g:copilot_filetypes = { 'markdown': v:false, }

" nvim specific utils
Plug 'nvim-lua/plenary.nvim'

" treesitter
Plug 'nvim-treesitter/nvim-treesitter', { 'do': ':TSUpdate' }
let s:treesitter_setup =<< trim EOF
  local languages = { 'bash', 'java', 'json', 'kotlin', 'lua', 'markdown', 'python', 'rust', 'swift', 'yaml' }
  -- only used inside of other languages, so they don't need the autocmd below
  local injected_languages = { 'comment', 'haskell', 'markdown_inline' }

  -- Upstream's markdown_inline is generated without support for [[wiki links]],
  -- which after/queries/markdown_inline/highlights.scm needs. The fork differs
  -- from upstream only by one commit that enables them. To upgrade:
  --   cd ~/src/github/tree-sitter-grammars/tree-sitter-markdown
  --   jj git fetch --remote origin
  --   # onto the revision in nvim-treesitter's lua/nvim-treesitter/parsers.lua
  --   jj rebase -r wiki-link -d <revision> && jj edit wiki-link
  --   # conflicts in src/ don't matter, this regenerates it
  --   (cd tree-sitter-markdown-inline && tree-sitter generate)
  --   jj git push -b wiki-link
  -- then update the revision here and run :TSUpdate.
  vim.api.nvim_create_autocmd('User', {
    group = vim.api.nvim_create_augroup('MyTreesitterParsers', { clear = true }),
    pattern = 'TSUpdate',
    callback = function()
      local info = require('nvim-treesitter.parsers').markdown_inline.install_info
      info.url = 'https://github.com/lehmacdj/tree-sitter-markdown'
      info.revision = 'a1f685da51187373b006e67877e597624ab0575b'
    end,
  })

  -- install_dir is prepended to the runtimepath, so these parsers and their
  -- queries win over the ones bundled with Neovim
  require('nvim-treesitter').setup {
    install_dir = vim.fn.stdpath('data') .. '/site',
  }
  -- only installs what is missing; :TSUpdate (also run by :PlugUpdate) upgrades
  if vim.fn.executable('tree-sitter') == 1 then
    require('nvim-treesitter').install(
      vim.list_extend(vim.list_slice(languages), injected_languages))
  end

  local group = vim.api.nvim_create_augroup('MyTreesitterFeatures', { clear = true })
  vim.api.nvim_create_autocmd('FileType', {
    group = group,
    pattern = languages,
    callback = function()
      -- New nvim-treesitter enables features via explicit Neovim APIs.
      vim.treesitter.start()
      vim.bo.indentexpr = "v:lua.require'nvim-treesitter'.indentexpr()"
      -- vim.treesitter.start() disables vim regex syntax by default.
      -- Re-enable it for markdown so after/syntax/markdown.vim rules
      -- (inline code spans, blockquote code blocks) still work.
      if vim.bo.filetype == 'markdown' then
        vim.bo.syntax = 'ON'
      end
    end,
  })
EOF
Defer s:treesitter_setup

" treesitter-powered text objects; must track nvim-treesitter's `main`
" branch to match the new-API setup above. Provides al/il (bullet subtree)
" in markdown, wired up in after/ftplugin/markdown.vim.
Plug 'nvim-treesitter/nvim-treesitter-textobjects', { 'branch': 'main' }
let s:textobjects_setup =<< trim EOF
  require'nvim-treesitter-textobjects'.setup {
    select = {
      lookahead = true,
      -- Select the whole bullet subtree linewise so operators like dal
      -- don't leave dangling indentation behind.
      selection_modes = { ['@list_item.outer'] = 'V' },
    },
  }
EOF
Defer s:textobjects_setup

" pickers / nvim specific ui
Plug 'stevearc/dressing.nvim'
Plug 'nvim-telescope/telescope.nvim'
Plug 'nvim-telescope/telescope-fzf-native.nvim', { 'do': 'make' }
nnoremap <Leader>o <Cmd>Telescope find_files<CR>
nnoremap <Leader>/ <Cmd>Telescope live_grep<CR>
nnoremap <Leader>b <Cmd>Telescope buffers<CR>
nnoremap <Leader>] <Cmd>Telescope grep_string<CR>
" backup binding for lsp references (overriden in lua/my/lsp.lua)
nnoremap g] <Cmd>Telescope grep_string<CR>
" finder resume
nnoremap <Leader>fr <Cmd>Telescope resume<CR>

" lsp
Plug 'neovim/nvim-lspconfig'
Plug 'folke/lsp-colors.nvim'

Plug 'nvimtools/none-ls.nvim'
  \| Plug 'gbprod/none-ls-shellcheck.nvim'

" completion
Plug 'saghen/blink.cmp', { 'tag': 'v1.*' }

" Snippets
Plug 'L3MON4D3/LuaSnip'
  \| Plug 'rafamadriz/friendly-snippets'
let s:luasnip_setup =<< trim EOF
require('luasnip').config.set_config {
  enable_autosnippets = true,
}
require('luasnip.loaders.from_vscode').lazy_load()
require('my.luasnippets').load()
EOF
Defer s:luasnip_setup

" language specific plugins
Plug 'neovimhaskell/haskell-vim'
" haskell block formatting: additional config in haskell after/ftplugin file
Plug 'sdiehl/vim-ormolu'
Plug 'nanotee/sqls.nvim'
Plug 'udalov/kotlin-vim'
Plug 'tvaintrob/bicep.vim'
Plug 'vito-c/jq.vim'
Plug 'google/vim-jsonnet'
Plug 'tpope/vim-scriptease' " vimscript
Plug 'lervag/vimtex' | let g:tex_flavor = 'latex'
Plug 'xu-cheng/brew.vim' " Brewfile
Plug 'LnL7/vim-nix'
Plug 'idris-hackers/idris-vim'
Plug 'kana/vim-textobj-user'
  \ | Plug 'neovimhaskell/nvim-hs.vim'
  \ | Plug 'liuchengxu/vim-which-key'
  \ | Plug 'isovector/cornelis', { 'do': 'stack build' }
Plug 'purescript-contrib/purescript-vim'
if isdirectory($HOME.'/opt/moss/.git')
  Plug $HOME.'/opt/moss', { 'rtp': 'packages/moss-vim' }
else
  Plug 'moss-lang/moss', { 'rtp': 'packages/moss-vim', 'branch': 'add-moss-vim' }
endif
Plug 'rust-lang/rust.vim'
" the fenced markdown languages need to be defined here, because otherwise they
" aren't set early enough for them to take effect
Plug 'tpope/vim-markdown'
let g:markdown_fenced_languages = [
  \ 'bash=sh',
  \ 'haskell',
  \ 'javascript',
  \ 'json',
  \ 'kotlin',
  \ 'python',
  \ 'rust',
  \ 'sql',
  \ 'swift',
  \ 'vim',
  \ 'xml',
\ ]
Plug 'wojciech-kulik/xcodebuild.nvim'
  \ | Plug 'MunifTanjim/nui.nvim'
Defer 'require"xcodebuild".setup { xcodebuild_offline = { enabled = true } }'
Plug 'Julian/lean.nvim'
let s:lean_setup =<< trim EOF
  require('lean').setup {
    mappings = true,
    lsp = {
      on_attach = require('my.lsp').on_attach,
    },
  }
EOF
Defer s:lean_setup
Plug 'lehmacdj/neuron.vim', { 'branch': 'patched-old-neuron' } " zettelkasten support

call plug#end()
call my#plugins#defer#RunDeferred()

augroup PluginAutoInstall
  autocmd!
  " Run PlugInstall if there are missing plugins automatically, profiling
  " shows this takes about 0.0003 seconds which is probably a reasonable cost
  " for the convenience. Performance probably slows more when there are more
  " plugins though so its a thing to watch out for. @performance
  autocmd VimEnter * if len(filter(values(g:plugs), '!isdirectory(v:val.dir)'))
    \| PlugInstall --sync | source $MYVIMRC
  \| endif
augroup END
