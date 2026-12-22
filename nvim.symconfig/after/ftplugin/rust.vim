nnoremap <buffer> <LocalLeader>r <Cmd>!RUST_BACKTRACE=1 cargo run<CR>
nnoremap <buffer> <LocalLeader>t <Cmd>!RUST_BACKTRACE=1 cargo test<CR>
nnoremap <buffer> <LocalLeader>m <Cmd>!cargo build<CR>
nnoremap <buffer> <LocalLeader>or <Cmd>!cargo run --release<CR>
