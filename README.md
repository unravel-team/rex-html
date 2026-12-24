# rex-html

rex-html shows an HTML file as pictures in a terminal pane.
It draws the page with WebKit, off screen, and sends the pictures with the Kitty graphics protocol.
It is made for [Rex](https://www.superlogical.com/rex), and it needs macOS on Apple Silicon.

```sh
rex-html render report.html --out report.png --width 1000
rex-html text report.html
```

`render` writes a PNG of the full page.
`text` prints the visible text of the page.
Both commands accept `--json`.

## Build from source

Install Zig 0.17, Git, Make, Bash and Python 3.

```sh
make check
make test
make build
bin/rex-html --help
```

rex-html uses the [GPL-3.0-or-later license](LICENSE).
