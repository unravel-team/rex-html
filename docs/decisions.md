# Design decisions

This file records the choices in rex-html 0.1, the reason for each, and what is not proven.

## How the viewer works

```text
rex-html view FILE
  |
  +-- src/render.m     Objective-C, with a C interface
  |     an off-screen WKWebView, as wide as the pane in pixels
  |     load a file, run JavaScript, write a PNG of a part of the page
  |
  +-- src/page.js      runs in each page
  |     page height, text, find marks, what a click hits, change counter
  |
  +-- src/view.zig     the viewer loop
  |     tiles, scroll, zoom, find, links, reload
  |
  +-- src/kitty.zig    Kitty graphics output
  +-- src/input.zig    keys, mouse reports and query answers
  +-- src/term.zig     raw mode, reads with a time limit, signals
  +-- src/rex.zig      open, setup, status, remove
```

## Decisions

### 1. A terminal program, not a Rex block

Rex 1.1.0-preview.2 (API revision 64) gives a Lua block text cells only.
A program in a terminal pane can draw pictures with the Kitty graphics protocol.
rex-html is therefore a normal terminal program, and the Rex part is one small Lua file.
The same program runs in Kitty and Ghostty.

### 2. One Objective-C file

WebKit is an Objective-C framework and has no C interface.
`src/render.m` wraps it in the C functions of `src/render.h`. Zig compiles it in the same build.
This is the one exception to "Zig only". The release build must run on a Mac, because it needs the macOS SDK.

### 3. The view is as tall as the page

The web view has the width of the pane and the full height of the page.
Each part of the page can then be drawn without scrolling the page.
A sticky sidebar appears one time, at its place in the page.

The other choice was a view as tall as the pane, scrolled for each tile.
That choice draws a sticky sidebar again in each tile and cuts it at tile borders.

The cost: a page that sizes parts of itself from the window height sees a very tall window.
The viewer measures the page two times and then stops, so such a page can show extra space or a cut end.

### 4. Tiles and Unicode placeholders

The page is cut into tiles as tall as the pane. Each tile is one PNG.
The viewer sends a tile one time, in base64 pieces of 4096 bytes at most, inside the escape sequences.
No shared memory and no file transfer is used, so the Rex client can be on another machine.

The pane shows rows of U+10EEEE placeholder cells. Each row names a tile and a row of that tile.
A scroll step writes text only. The terminal keeps six tiles at most.
While the user reads, the viewer sends the tile below and the tile above.

The placeholder format is the one that the built-in Rex file viewer writes: a 24-bit text color for the image ID, row and column marks on the first cell of a row, and bare placeholders after it.

### 5. PNG encoding in the shim

ImageIO writes the PNG in `src/render.m`. Zig has no PNG code.
`tests/test-cli.py` reads the PNG with a small reader of its own, so the pixel test does not share code with the writer.

### 6. Page scale from the cell height

A terminal does not report the screen scale.
The viewer sets the page zoom to the cell height divided by 16 pixels.
Page text is then about as large as terminal text, on a normal screen and on a Retina screen.
The `+`, `-` and `0` keys change the zoom on top of that.

### 7. Find marks are boxes in the document

The first version marked matches with the CSS Custom Highlight API.
WebKit paints these highlights late in a view that is off screen. A snapshot right after a search did not show them.
The page script now adds boxes above the page. A snapshot holds them with no wait.
The change counter ignores these boxes.

### 8. Reload by polling

The viewer reads the file size, time and inode three times a second.
This follows a file that a program replaces by rename, which a watch on the open file does not.
A page that changes itself is drawn again: the page script counts changes with a `MutationObserver`.

### 9. Links

A click asks the page what is at that point.
A link in the page scrolls. A link to a local HTML file loads it. Any other link opens outside the pane.
In a Rex pane the viewer runs `rex open`, which opens the target on the machine of the person who looks at the pane.
In other terminals it runs `open`.
A click on something that is not a link goes to the page as a click event.
A page with its own buttons can then react.

### 10. The Rex action starts rex-html by name

`rex_html.lua` holds no path of a machine. It starts `rex-html` through the login shell environment, as Rex documents.
The file is then the same on each machine, and a dotfiles repository can hold it.
The cost: `rex-html` must be on the `PATH` of the login shell.

`rex-html open` knows its own path. It starts the viewer with that path and no shell.

### 11. setup is careful with files that it does not own

`setup` writes `rex_html.lua` with a first line that marks it. It does not replace a file without that line.
It adds one line to `init.lua` with a marker comment. It does not write to an `init.lua` that is a link.
It runs `rex config check` before and after the change. If the second check fails, it restores both files.
It does not run `rex config reload`. The user runs that command to load the new configuration into a running server.

### 12. No default key binding

The action is in the command palette only. The README shows the line that binds a key.

### 13. Only `skill show`

The brief for 0.1 names `skill show` only. `skill setup`, `skill status` and `skill remove` from the CLI principles are not in 0.1.

### 14. One platform

0.1 builds for macOS on Apple Silicon. A Linux backend with a headless browser is a later step.
`install.sh` refuses other systems.

### 15. The release archive has the same bytes for the same commit

The release build has no debug symbols. Those symbols hold the path of the checkout and the time of each object file in the Zig cache.
`scripts/package.sh` gives each file in the archive the time of the HEAD commit and owner 0.
It writes no gzip time stamp and no macOS extended attributes.
A person who publishes can then build again and compare the SHA-256 with the one in the release.
This is proven on one Mac, in one checkout. Another machine or another Zig cache path is not tested.

## What the tests prove

`make test` needs WebKit and no Rex. It proves these items:

- The argument rules, the Kitty encoder and the input parser.
- Page pictures at known pixels, page text, find marks and click targets.
- `render` and `text` through the executable.
- The exit with status 1 for a terminal with no graphics.
- The `o` key and web links, with a stand-in `open` and `rex`.
- `setup`, `status` and `remove`, with a stand-in `rex`.
- The installer, with a release directory on this machine.

`make test-rex` uses a private Rex server. It proves these items:

- The pane holds U+10EEEE placeholders and no raw graphics commands.
- Keys and the wheel change the placeholder rows.
- Zoom and find work.
- A click on `#section` scrolls. A link to a local file loads that file.
- A changed file shows within 2 seconds.
- `setup` passes the real `rex config check`.
- The `html_open` action opens the viewer.
- `rex-html open` makes a split.

## What is not proven

- No test looked at pixels in the Rex app. The private server has no app attached. The tests prove what the pane holds, and the page pictures are tested apart from the pane.
- Rex for iOS and Rex for Windows are not tested.
- A client on another machine than the server is not tested.
- The page scale on a Retina client is not tested. It depends on the cell size that the app reports.
- `rex.ui.input` in the action is not tested, because it needs the app. The tests pass the path as an argument.
- `rex open` needs Remote Control in the app. The tests use a stand-in.
- Scroll speed on a slow link is not measured.
- Off-screen WebKit ran under a logged-in macOS user. A server that starts with no user session is not tested.

## Not in 0.1

- OSC 7501 status reports while a slow page draws.
- Remote pages as the main input, forms, text selection, tabs, history.
- `rex-html update` and release notes.
