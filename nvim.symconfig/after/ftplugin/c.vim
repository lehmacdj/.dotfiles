nnoremap <buffer> <LocalLeader>m <Cmd>!make %:r<CR>
nnoremap <buffer> <LocalLeader>r <Cmd>!./%:r<CR>
nnoremap <buffer> <LocalLeader>d <Cmd>!valgrind --track-origins=yes ./%:r<CR>
