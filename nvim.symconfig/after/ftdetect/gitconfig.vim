silent! augroup! GitConfigHighlight
augroup GitConfigHighlight
    autocmd!
    autocmd BufNewFile,BufRead *gitconfig* setlocal filetype=gitconfig
    autocmd BufNewFile,BufRead */git.symconfig/config setlocal filetype=gitconfig
augroup END
