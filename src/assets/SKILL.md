---
name: rex-html
description: Use rex-html to show an HTML file as pictures in a Rex terminal pane, to write a PNG of a full HTML page, or to read the visible text of an HTML page. Use it for local .html reports, design documents and pages that draw themselves with scripts. Needs macOS.
---

# rex-html

rex-html draws a local HTML file with WebKit, off screen.
It is a standalone CLI. Use the `rex-html` executable on PATH.
It does not call a model and it does not read the network, except for what the page itself loads.

## Read a page without a terminal

Use these two commands when you need what a page says or how it looks.
They need no terminal and no Rex.

```sh
rex-html text report.html
rex-html text report.html --json
rex-html render report.html --out /tmp/report.png --width 1000
rex-html render report.html --out /tmp/report.png --json
```

`text` prints the visible text of the page, after the page scripts ran.
With `--json` it prints `{"status":"ok","title":...,"text":...}`.

`render` writes one PNG of the full page.
`--width` is the page width in pixels, from 100 to 10000. The default is 1200.
With `--json` it prints `{"status":"ok","out":...,"width":...,"height":...}`.
A long page gives a tall PNG. Read the height before you open the picture.

## Show a page to the person

```sh
rex-html open report.html
```

In a Rex pane, `open` makes a split beside the pane that runs it, and shows the page there.
The command returns at once. The person closes the viewer with `q`.
Outside Rex, `open` is the same as `view`.

`rex-html view FILE` takes over the terminal that runs it, until the person presses `q`.
Do not run `view` in your own shell: it needs a terminal with Kitty graphics and a person at the keys.
Without such a terminal it exits with status 1.

The viewer loads the file again when the file changes. To update what the person sees, write the file again.

Keys in the viewer: `j` `k` arrows scroll, `space` `b` page, `g` `G` top and bottom, `+` `-` `0` zoom,
`/` find, `n` `N` next and previous match, `r` reload, `o` open in the default browser, `q` close.
The mouse wheel scrolls. A click follows a link.

## Rex setup

```sh
rex-html setup
rex-html status
rex-html remove
```

`setup` writes `rex_html.lua` next to the Rex configuration file and adds one line to `init.lua`.
This adds the action `html_open` ("HTML: Open beside this pane") to the Rex command palette.
It binds no key. `status` reports what is installed. `remove` takes both changes back.
Ask the person before you run `setup` or `remove`: they change the Rex configuration of the person.

## Exit status

| Status | Meaning |
| --- | --- |
| 0 | Success |
| 1 | The command failed. One line on stderr says why. |
| 2 | The command line is wrong. Usage is on stderr. |

## Limits

- Local files only. A link to a web address opens in the default browser.
- The page is a picture. The person cannot select text or type into forms.
- Animations that wait for a visible window do not run.
- macOS only, on Apple Silicon.
