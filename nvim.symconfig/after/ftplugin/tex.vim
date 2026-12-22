" Wrap lines at 80 automatically
" setlocal textwidth=80

" Make c a new surround command for a latex command
" e.g. ysapc[arg] would surround a paragraph like \arg{[paragraph]}
let g:surround_{char2nr('c')} = "\\\1command\1{\r}"

setlocal spell

" soft wrap instead of hard wrapping in latex mode
setlocal wrap linebreak
nnoremap <buffer> j gj
nnoremap <buffer> k gk

nnoremap <buffer> <LocalLeader>o <Cmd>!open %:r.pdf<CR><CR>
nnoremap <buffer> <LocalLeader>m <Cmd>make<CR>
nnoremap <buffer> <LocalLeader>s <Cmd>VimtexCompile<CR>
nnoremap <buffer> <LocalLeader>e <Cmd>VimtexErrors<CR>
nnoremap <buffer> <LocalLeader>c <Cmd>!md5 %:r.pdf<CR>
