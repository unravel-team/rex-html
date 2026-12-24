# rex-html

rex-html shows an HTML file in a terminal pane, as a real page with styles, tables, pictures and scripts.
It is made for [Rex](https://www.superlogical.com/rex), a terminal multiplexer.
It also works in Kitty and Ghostty.

Rex shows an HTML file as source text.
rex-html draws the page with the WebKit engine of macOS, off screen, and sends pictures of it to the pane.
The pictures travel with the Kitty graphics protocol, a terminal standard that carries images.
The page therefore appears on every Rex client that shows the pane: a Mac, a phone, or another machine.

rex-html needs macOS on Apple Silicon. Version 0.1 has no Linux build.

## Install

```sh
sh -c "$(curl -fsSL https://raw.githubusercontent.com/unravel-team/rex-html/main/install.sh)"
rex-html setup
```

The installer puts `rex-html` in `~/.local/bin`. It uses no `sudo` and it does not edit your shell files.
`rex-html setup` adds one action to Rex. See [Rex action](#rex-action).

To build from source, see [Build from source](#build-from-source).

## Try it

```sh
rex-html open report.html
```

In a Rex pane, `open` makes a split beside the pane and shows the page there.
In any other terminal, `open` shows the page in that terminal.

| Key | Action |
| --- | --- |
| `j`, `k`, arrows | Scroll down and up |
| `space`, `b` | Scroll one page down and up |
| `g`, `G` | Go to the top and to the bottom |
| `+`, `-`, `0` | Zoom in, zoom out, and reset the zoom |
| `/` | Find text. Type the text, then press Enter |
| `n`, `N` | Go to the next and to the previous match |
| `Escape` | Remove the find marks |
| `r` | Load the file again |
| `o` | Open the file in the default browser |
| `q` | Close the viewer |

The mouse wheel scrolls.
A click follows a link.
A link to a place in the same page scrolls to it.
A link to another local HTML file loads that file.
Any other link opens in the default app.

When the file changes on disk, the viewer loads it again and keeps the scroll position.
This makes it a live preview for a page that a program or an agent writes.

## Commands

| Command | Action |
| --- | --- |
| `rex-html view FILE` | Show the page in this terminal |
| `rex-html open FILE` | In Rex, show the page in a split beside this pane |
| `rex-html render FILE --out PNG [--width N]` | Write a PNG of the full page |
| `rex-html text FILE` | Print the visible text of the page |
| `rex-html setup` | Add the Rex action |
| `rex-html status` | Report the state of the Rex action |
| `rex-html remove` | Remove the Rex action |
| `rex-html skill show` | Print the guide for agents |
| `rex-html --version` | Print the version |

Each command accepts `--help`.
`render`, `text`, `setup`, `status` and `remove` accept `--json` and then print one JSON object.

`render` and `text` need no terminal.
They are useful in scripts and for agents:

```sh
rex-html render report.html --out report.png --width 1000
rex-html text report.html
```

Exit status 0 means success.
Status 1 means that the command failed, with one line on stderr.
Status 2 means that the command line is wrong.

`view` needs a terminal that knows the Kitty graphics protocol.
In any other terminal it exits with status 1 and this line:

```text
rex-html: view needs a terminal with Kitty graphics. This terminal did not answer the Kitty graphics query.
```

## Rex action

```sh
rex-html setup
rex config reload
```

`setup` writes `rex_html.lua` next to the Rex configuration file and adds this line to `init.lua`:

```lua
require("rex_html")  -- added by rex-html setup
```

Rex then has the action "HTML: Open beside this pane" in its command palette.
The action asks for a file and opens the viewer in a split beside the focused pane.
A relative path starts at the directory of the focused pane.

`setup` finds the configuration as Rex does: `REX_CONFIG`, then `$XDG_CONFIG_HOME/rex`, then `~/.config/rex`.
After the change, `setup` runs `rex config check`. If the check reports an error, `setup` puts both files back.
`setup` does not change an `init.lua` that is a link, because another tool manages such a file.
It then prints the line to add.

The action binds no key. To bind one, add a line such as this to `init.lua`:

```lua
rex.bind("cmd+shift+h", "html_open")
```

The action starts `rex-html` by name, so `rex-html` must be on the `PATH` of your login shell.

`rex-html status` reports what is installed.
`rex-html remove` deletes `rex_html.lua` and the line in `init.lua`.

## For agents

`rex-html skill show` prints a guide that teaches an agent how to use the tool.
An agent reads a page with `rex-html text` and `rex-html render`.
It shows a page to a person with `rex-html open`.

## Limits

- The page is a picture. You cannot select text or type into forms.
- The input is a local file. A link to a web address opens in your browser.
- The viewer draws the full page as one tall view. A page that sizes parts of itself from the window height can look different from a browser.
- A page that scrolls inside a fixed frame shows only the first screen of that frame.
- Animations that wait for a visible window do not run.
- One picture holds 297 rows and 297 columns of cells at most. A larger pane shows the page in its top left part.
- The viewer chooses the page scale from the cell size that the terminal reports. If the text is too small or too large, use `+` and `-`.

## Build from source

Install Zig 0.17, Git, Make, Bash and Python 3. The build needs the macOS SDK from the Xcode command line tools.

```sh
make check
make test
make build
bin/rex-html --help
```

`make test` runs the unit tests, the command tests and the installer test. It needs WebKit, and no Rex.
`make test-rex` runs the viewer in a pane of a private Rex server. It needs `rex` on `PATH`.
The private server uses a temporary directory. It never reads your Rex configuration or your sessions.
`make install` builds with the gates and copies `rex-html` to `~/.local/bin`.
`make release` writes `dist/rex-html_VERSION_darwin_arm64.tar.gz` and `dist/SHA256SUMS`. It does not tag, push or publish.
The same commit gives the same archive bytes on the same machine, so you can build again and compare the SHA-256.

The version is `VERSION` plus the Git commit count, for example `0.1.12`.

See [Design decisions](docs/decisions.md) for how the viewer works and why.
See [Zig CLI principles](docs/cli-principles.md) for the rules that the command line follows.

## License

rex-html uses the [GPL-3.0-or-later license](LICENSE).
Copyright (C) 2026 Unravel.tech, Vedang Manerikar.
[NOTICE](NOTICE) lists the origin of the Unicode data in the source.

"Rex" is a product of Superlogical. rex-html is a separate project and is not made by Superlogical.
