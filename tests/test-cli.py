#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
"""Run the rex-html executable on the fixtures and read what it writes.

  test-cli.py EXECUTABLE FIXTURE_DIR

The PNG reader here uses only zlib, so it does not share code with the
program that wrote the PNG.
"""
import fcntl
import json
import os
import pty
import select
import struct
import subprocess
import sys
import tempfile
import termios
import time
import zlib


def run(exe, *args):
    return subprocess.run([exe, *args], capture_output=True, text=True, timeout=120)


def read_png(path):
    """Return (width, height, rows) for an 8-bit RGB or RGBA PNG."""
    with open(path, "rb") as handle:
        data = handle.read()
    assert data[:8] == b"\x89PNG\r\n\x1a\n", "not a PNG file"
    at, packed, header = 8, b"", None
    while at < len(data):
        length, kind = struct.unpack(">I4s", data[at:at + 8])
        body = data[at + 8:at + 8 + length]
        if kind == b"IHDR":
            header = struct.unpack(">IIBBBBB", body)
        elif kind == b"IDAT":
            packed += body
        at += 12 + length
    width, height, depth, color, _, _, interlace = header
    assert depth == 8 and color in (2, 6) and interlace == 0, "unexpected PNG layout %r" % (header,)
    size = 4 if color == 6 else 3
    raw = zlib.decompress(packed)
    stride = width * size
    rows, previous = [], bytearray(stride)
    for y in range(height):
        start = y * (stride + 1)
        kind, line = raw[start], bytearray(raw[start + 1:start + 1 + stride])
        for i in range(stride):
            left = line[i - size] if i >= size else 0
            up = previous[i]
            corner = previous[i - size] if i >= size else 0
            if kind == 1:
                line[i] = (line[i] + left) & 255
            elif kind == 2:
                line[i] = (line[i] + up) & 255
            elif kind == 3:
                line[i] = (line[i] + (left + up) // 2) & 255
            elif kind == 4:
                guess = left + up - corner
                near = min((abs(guess - left), 0), (abs(guess - up), 1), (abs(guess - corner), 2))[1]
                line[i] = (line[i] + (left, up, corner)[near]) & 255
        rows.append(line)
        previous = line
    return width, height, [[tuple(row[x * size:x * size + 3]) for x in range(width)] for row in rows]


def expect(condition, message):
    if not condition:
        sys.exit("test-cli: " + message)


def test_render(exe, fixtures, work):
    out = os.path.join(work, "table.png")
    done = run(exe, "render", os.path.join(fixtures, "table.html"), "--out", out, "--width", "1000", "--json")
    expect(done.returncode == 0 and done.stderr == "", "render failed: %r" % (done,))
    expect(json.loads(done.stdout) == {"status": "ok", "out": out, "width": 1000, "height": 3000},
           "render --json printed %r" % done.stdout)
    expect(list(json.loads(done.stdout)) == ["status", "out", "width", "height"], "render --json field order")
    width, height, rows = read_png(out)
    expect((width, height) == (1000, 3000), "PNG is %d x %d" % (width, height))
    # (x, y, color): the fixture puts each box at a fixed place.
    regions = [
        (0, 0, (255, 0, 0)), (199, 99, (255, 0, 0)), (200, 50, (255, 255, 255)), (100, 100, (255, 255, 255)),
        (800, 0, (0, 0, 255)), (999, 99, (0, 0, 255)), (799, 50, (255, 255, 255)),
        (310, 201, (255, 230, 128)), (321, 201, (255, 255, 255)),
        (0, 2399, (255, 255, 255)), (999, 2400, (0, 128, 0)), (500, 2499, (0, 128, 0)), (500, 2500, (255, 255, 255)),
        (999, 2999, (255, 255, 255)),
    ]
    for x, y, color in regions:
        expect(rows[y][x] == color, "pixel (%d, %d) is %r, expected %r" % (x, y, rows[y][x], color))

    done = run(exe, "render", os.path.join(fixtures, "table.html"), "--out", out, "--width", "640")
    expect(done.returncode == 0 and done.stdout == "Wrote %s (640 x 3000 pixels)\n" % out, "render printed %r" % (done,))
    expect(read_png(out)[0] == 640, "--width 640 did not set the PNG width")


def test_text(exe, fixtures):
    done = run(exe, "text", os.path.join(fixtures, "table.html"))
    expect(done.returncode == 0 and done.stderr == "", "text failed: %r" % (done,))
    for word in ["Quarterly report", "Jump to totals", "Region", "Units", "North", "120", "South", "80", "Totals", "Company site"]:
        expect(word in done.stdout, "text output lacks %r: %r" % (word, done.stdout))
    expect("<td>" not in done.stdout and "border-collapse" not in done.stdout, "text output holds markup")
    done = run(exe, "text", os.path.join(fixtures, "table.html"), "--json")
    value = json.loads(done.stdout)
    expect(list(value) == ["status", "title", "text"] and value["status"] == "ok", "text --json printed %r" % done.stdout)
    expect(value["title"] == "Quarterly report" and "North\t120" in value["text"], "text --json content %r" % value)


def test_failures(exe, fixtures, work):
    done = run(exe, "text", os.path.join(work, "missing.html"))
    expect(done.returncode == 1 and done.stdout == "", "a missing file gave %r" % (done,))
    expect(done.stderr.startswith("rex-html: cannot read ") and done.stderr.count("\n") == 1,
           "a missing file printed %r" % done.stderr)
    done = run(exe, "render", os.path.join(fixtures, "table.html"))
    expect(done.returncode == 2 and done.stdout == "", "render with no --out gave %r" % (done,))
    expect(done.stderr.startswith("render needs --out PNG.\nUsage: rex-html render"), "usage error printed %r" % done.stderr)
    for command in ["view", "render", "text"]:
        done = run(exe, command, "--help")
        expect(done.returncode == 0 and done.stdout.startswith("Usage: rex-html " + command) and done.stderr == "",
               "%s --help gave %r" % (command, done))


def view_in_pty(exe, page, answers):
    """Run the viewer in a terminal that this test plays. `answers` maps a
    query to the reply of the terminal. Return (status, stderr, output)."""
    parent, child = pty.openpty()
    viewer = subprocess.Popen([exe, "view", page], stdin=child, stdout=child, stderr=subprocess.PIPE)
    os.close(child)
    seen = b""
    try:
        while viewer.poll() is None:
            if select.select([parent], [], [], 0.05)[0]:
                try:
                    seen += os.read(parent, 65536)
                except OSError:
                    break
                for query, reply in list(answers.items()):
                    if query in seen:
                        os.write(parent, reply)
                        del answers[query]
        return viewer.wait(timeout=10), viewer.stderr.read().decode(), seen
    finally:
        viewer.kill()
        os.close(parent)


class Terminal:
    """A terminal with Kitty graphics, played by this test: 100 by 30 cells
    of 8 by 16 pixels, with mouse reports in cells."""

    def __init__(self, exe, page, env):
        self.parent, child = pty.openpty()
        fcntl.ioctl(child, termios.TIOCSWINSZ, struct.pack("HHHH", 30, 100, 0, 0))
        self.viewer = subprocess.Popen([exe, "view", page], stdin=child, stdout=child, stderr=subprocess.PIPE, env=env)
        os.close(child)
        self.seen = b""
        self.wait(b"\x1b[c", "the start-up queries")
        os.write(self.parent, b"\x1b_Gi=31;OK\x1b\\\x1b[6;16;8t\x1b[?1016;0$y\x1b[?62;22c")
        self.wait(b"table.html  0%", "the first screen")

    def read(self, seconds):
        if select.select([self.parent], [], [], seconds)[0]:
            try:
                self.seen += os.read(self.parent, 1 << 20)
            except OSError:
                pass

    def wait(self, text, what, seconds=10.0):
        deadline = time.time() + seconds
        while text not in self.seen:
            expect(time.time() < deadline and self.viewer.poll() is None,
                   "the viewer did not show %s. Its stderr: %r" % (what, self.viewer.stderr.read() if self.viewer.poll() is not None else b""))
            self.read(0.05)
        self.seen = self.seen.split(text, 1)[1]

    def send(self, data):
        os.write(self.parent, data)

    def close(self):
        """Press q. Keep reading, as a real terminal does, until the viewer ends."""
        self.send(b"q")
        deadline = time.time() + 10
        try:
            while self.viewer.poll() is None:
                expect(time.time() < deadline, "q did not close the viewer")
                self.read(0.05)
        finally:
            self.viewer.kill()
        self.read(0.2)
        os.close(self.parent)
        return self.viewer.returncode


def test_view_opens_outside(exe, fixtures, work):
    """o and links that leave the page run `open`, or `rex open` in a Rex pane."""
    page = os.path.join(fixtures, "table.html")
    tools, log = os.path.join(work, "tools"), os.path.join(work, "opened.txt")
    os.mkdir(tools)
    for name in ["open", "rex"]:
        with open(os.path.join(tools, name), "w") as handle:
            handle.write('#!/bin/sh\necho "%s $*" >> "%s"\n' % (name, log))
        os.chmod(os.path.join(tools, name), 0o755)
    base = {k: v for k, v in os.environ.items() if not k.startswith("REX_")}
    base["PATH"] = tools + os.pathsep + base["PATH"]

    def opened():
        with open(log) as handle:
            return handle.read().splitlines()

    terminal = Terminal(exe, page, base)
    terminal.send(b"o")
    terminal.wait(b"opened outside the pane", "the note after o")
    expect(opened() == ["open " + page], "o ran %r" % opened())
    # The link to https://example.com is at 600 pixels. After a scroll of
    # 30 rows it is at 120 pixels, which is cell row 8 from 1.
    terminal.send(b"j" * 10)
    terminal.wait(b"table.html  18%", "the scrolled page")
    terminal.send(b"\x1b[<0;6;9M\x1b[<0;6;9m")
    terminal.wait(b"opened outside the pane", "the note after a click on a web link")
    expect(opened()[-1] == "open https://example.com/report?x=1", "the web link ran %r" % opened())
    # The link to paper.pdf is at 800 pixels: 320 pixels down, cell row 21.
    terminal.send(b"\x1b[<0;6;21M")
    terminal.wait(b"opened outside the pane", "the note after a click on a PDF link")
    expect(opened()[-1] == "open " + os.path.join(fixtures, "paper.pdf"), "the PDF link ran %r" % opened())
    expect(terminal.close() == 0, "q did not end the viewer with status 0")
    for mode in [b"\x1b[?1049l", b"\x1b[?25h", b"\x1b[?1000l"]:
        expect(mode in terminal.seen, "the viewer did not restore the terminal: %r is missing" % mode)

    terminal = Terminal(exe, page, dict(base, REX_BLOCK="block:test"))
    terminal.send(b"o")
    terminal.wait(b"opened outside the pane", "the note after o in a Rex pane")
    expect(opened()[-1] == "rex open " + page, "o in a Rex pane ran %r" % opened())
    terminal.close()

    # A tool that fails leaves a note and the viewer stays open.
    with open(os.path.join(tools, "open"), "w") as handle:
        handle.write("#!/bin/sh\nexit 3\n")
    terminal = Terminal(exe, page, base)
    terminal.send(b"o")
    terminal.wait(b"cannot open it: open failed", "the note after a failed open")
    expect(terminal.close() == 0, "the viewer did not survive a failed open")


def test_view_needs_graphics(exe, fixtures):
    page = os.path.join(fixtures, "table.html")
    expected = "rex-html: view needs a terminal with Kitty graphics. "
    done = subprocess.run([exe, "view", page], stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=30)
    expect(done.returncode == 1 and done.stdout == "", "view with no terminal gave %r" % (done,))
    expect(done.stderr == expected + "Standard input or output is not a terminal.\n", "view with no terminal printed %r" % done.stderr)
    # A terminal that answers the device query and knows no graphics.
    status, stderr, seen = view_in_pty(exe, page, {b"\x1b[c": b"\x1b[?62;22c"})
    expect(status == 1, "view in a terminal with no graphics ended with status %r" % status)
    expect(stderr == expected + "This terminal did not answer the Kitty graphics query.\n", "view printed %r" % stderr)
    expect(b"\x1b[?1049h" not in seen, "view changed the screen of a terminal that it cannot use")
    # A terminal that answers nothing at all.
    status, stderr, _ = view_in_pty(exe, page, {})
    expect(status == 1 and stderr.startswith(expected) and stderr.count("\n") == 1, "a silent terminal gave %r %r" % (status, stderr))
    # A terminal that refuses the graphics query.
    status, stderr, _ = view_in_pty(exe, page, {b"\x1b[c": b"\x1b_Gi=31;EINVAL: unsupported\x1b\\\x1b[?62c"})
    expect(status == 1 and stderr.startswith(expected), "a terminal that refuses graphics gave %r %r" % (status, stderr))


def main():
    exe, fixtures = os.path.abspath(sys.argv[1]), os.path.abspath(sys.argv[2])
    with tempfile.TemporaryDirectory(prefix="rex-html-test-") as work:
        test_render(exe, fixtures, work)
        test_text(exe, fixtures)
        test_failures(exe, fixtures, work)
        test_view_needs_graphics(exe, fixtures)
        test_view_opens_outside(exe, fixtures, work)


if __name__ == "__main__":
    main()
