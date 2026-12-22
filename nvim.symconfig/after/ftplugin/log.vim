function HideBeforeGreater()
    call matchadd('Conceal', '^.*> ')
    setlocal conceallevel=3
endfunction

nnoremap <buffer> <LocalLeader>h> <Cmd>call HideBeforeGreater()<CR>
