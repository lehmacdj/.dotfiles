---
name: serve-page
description: Put a local HTML page, report or directory online for the user on their phone or another device, through this machine's permanent web server on Tailscale. Use when a page made for the user should be readable away from this machine, or when they ask for a page's URL. Not for public hosting or for a project's dev server.
---

`serve-page` (in `~/.dotfiles/bin`, on `PATH`) registers pages with one web server that a launch agent keeps running for all projects. Only devices on the user's tailnet can reach it.

```bash
serve-page add graph-questions tmp/questions.html  # prints the URL
serve-page list                                    # every page and its file
serve-page url graph-questions                     # print the URL again
serve-page rm graph-questions                      # stop serving; the file stays
```

- Don't start another web server or `tailscale serve` for a static page.
- Start the name with the project, as in `graph-questions`. Names are shared by all projects, and `add` refuses one that serves something else. Don't use `--replace` or `rm` on another project's page.
- The file is read again at each request, so edit it in place. Keep the name for later versions: the user can keep the page open or bookmarked.
- A page with other files beside it needs its own directory with an `index.html`. Everything in a served directory can be read, except names that start with a dot, so don't serve a whole repository or anything with secrets.
- All pages share one origin, and so one `localStorage`. Start its keys with the project's name.
- The address is plain `http`, so `navigator.clipboard` and other APIs for secure contexts are missing. Give a copy button a fallback.
- In a sandbox that blocks localhost, Tailscale or `~/.local/share`, the command needs to run outside of it.

If the server doesn't answer, run `serve-page install`, which also restarts it. Its log is `~/Library/Logs/serve-page.log`. macOS may refuse it files in `~/Documents`, `~/Desktop`, `~/Downloads` and iCloud Drive.
