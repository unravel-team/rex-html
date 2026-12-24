#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Unravel.tech, Vedang Manerikar
"""Run rex-html view in a pane of a private Rex server and read the pane.

  test-rex.py EXECUTABLE FIXTURE_DIR

The script starts a Rex server of its own on a socket in a temporary
directory. Its configuration is the one that rex-html setup writes there. It never reads the Rex
configuration of the user and never touches a running Rex session. No Rex
app is attached, so the script proves what the pane holds, not its pixels.
"""
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time

PLACEHOLDER = "\U0010eeee"
# The first marks of the Kitty graphics protocol. Mark N stands for row N.
MARKS = [0x0305, 0x030D, 0x030E, 0x0310, 0x0312, 0x033D, 0x033E, 0x033F, 0x0346, 0x034A, 0x034B, 0x034C,
         0x0350, 0x0351, 0x0352, 0x0357, 0x035B, 0x0363, 0x0364, 0x0365, 0x0366, 0x0367, 0x0368, 0x0369,
         0x036A, 0x036B, 0x036C, 0x036D, 0x036E, 0x036F]
COLUMNS, ROWS = 100, 30
# The private server has no app, so it reports cells of 8 by 16 pixels.
CELL_WIDTH, CELL_HEIGHT = 8, 16


def fail(message):
    raise AssertionError(message)


class Lab:
    def __init__(self, exe):
        self.exe = exe
        self.rex = shutil.which("rex") or sys.exit("test-rex: rex is not on PATH. The test needs the Rex command-line tool.")
        self.root = tempfile.mkdtemp(prefix="rex-html-lab-")
        self.socket = "unix://" + os.path.join(self.root, "sock")
        # No REX_ variable of the caller may point a command at a live server.
        self.env = {k: v for k, v in os.environ.items() if not k.startswith("REX_")}
        self.env["REX_SERVER"] = self.socket
        # The action starts "rex-html" by name, so the server must find it.
        self.env["PATH"] = os.path.dirname(exe) + os.pathsep + self.env["PATH"]
        self.server = None

    def call(self, *args, check=True):
        done = subprocess.run([self.rex, "-S", self.socket, "--autostart=false", *args],
                              capture_output=True, text=True, timeout=30, env=self.env)
        if check and done.returncode != 0:
            fail("rex %s failed: %s" % (" ".join(args[:3]), done.stderr.strip()))
        return done.stdout

    def api(self, method, payload):
        return json.loads(self.call("api", "call", method, json.dumps(payload)) or "{}")

    def setup(self):
        """Run rex-html setup on the configuration of the private server.
        This runs the real `rex config check`."""
        env = dict(self.env, XDG_CONFIG_HOME=os.path.join(self.root, "config"))
        done = subprocess.run([self.exe, "setup", "--json"], capture_output=True, text=True, timeout=60, env=env)
        if done.returncode != 0:
            fail("rex-html setup failed: %s" % done.stderr.strip())
        report = json.loads(done.stdout)
        self.config = os.path.join(report["directory"], "init.lua")
        if report["status"] != "installed" or not os.path.exists(self.config):
            fail("rex-html setup printed %r" % done.stdout)

    def start(self):
        log = open(os.path.join(self.root, "server.log"), "w")
        self.server = subprocess.Popen(
            [self.rex, "server", "run", "--listen", self.socket, "--state-dir", os.path.join(self.root, "state"),
             "--config", self.config, "--restore=false"],
            stdout=log, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL, env=self.env)
        deadline = time.time() + 15
        while "terminal.shell" not in self.call("block", "types", check=False):
            if time.time() > deadline or self.server.poll() is not None:
                fail("the private Rex server did not start. See %s/server.log" % self.root)
            time.sleep(0.2)

    def stop(self):
        if self.server and self.server.poll() is None:
            self.server.terminate()
            try:
                self.server.wait(timeout=10)
            except subprocess.TimeoutExpired:
                self.server.kill()
        shutil.rmtree(self.root, ignore_errors=True)

    def view(self, label, path):
        """Open a session whose one pane runs the viewer."""
        created = json.loads(self.call("new", label, "--shell=none", "--json", "--", self.exe, "view", path))
        return Pane(self, created["session_id"], created["initial_windows"][0]["block_ids"][0])


class Pane:
    def __init__(self, lab, session, block):
        self.lab, self.session, self.block = lab, session, block
        self.target = {"session_id": session, "block_id": block}
        # With no app attached, a pane has no size until a client gives one.
        lab.api("block.method", dict(self.target, method="resize", args={"columns": COLUMNS, "rows": ROWS}))

    def key(self, *keys):
        self.lab.call("send-key", "-s", self.session, "-b", self.block, *keys)

    def click(self, column, row):
        """Press the left button on a cell. Cells count from zero."""
        payload = {"x": column, "y": row, "button": "left", "action": "press"}
        self.lab.api("block.event", dict(self.target, event={"type": "mouse", "payload": payload}))

    def wheel(self, delta):
        """Turn the wheel over the pane. A positive delta scrolls down."""
        payload = {"x": 5, "y": 5, "delta_y": delta}
        self.lab.api("block.event", dict(self.target, event={"type": "wheel", "payload": payload}))

    def type(self, text):
        self.lab.call("send", "-s", self.session, "-b", self.block, text)

    def capture(self):
        return self.lab.call("capture", "-s", self.session, "-b", self.block, "--format=vt", check=False)

    def closed(self):
        blocks = self.lab.call("capture", "-s", self.session, "-b", self.block, check=False)
        return blocks == ""

    def screen(self):
        return Screen(self.capture())

    def wait(self, what, accept, seconds=5.0):
        """Read the pane until `accept(screen)` holds. Return that screen."""
        deadline = time.time() + seconds
        while True:
            screen = self.screen()
            if accept(screen):
                return screen
            if time.time() > deadline:
                fail("timeout: %s. The pane shows rows %r and status %r" % (what, screen.rows[:3], screen.status))
            time.sleep(0.1)


class Screen:
    """What a capture says: per line, the image and the image row it shows."""

    def __init__(self, text):
        self.text = text
        self.rows = []
        self.status = ""
        for line in text.split("\n"):
            if PLACEHOLDER in line:
                color = re.search(r"\x1b\[38;2;(\d+);(\d+);(\d+)m" + PLACEHOLDER, line)
                image = (int(color[1]) << 16) | (int(color[2]) << 8) | int(color[3])
                mark = ord(line[line.index(PLACEHOLDER) + 1])
                self.rows.append((image, MARKS.index(mark), line.count(PLACEHOLDER)))
            elif "\x1b[7m" in line:
                self.status = re.sub(r"\x1b\[[0-9;]*m", "", line).strip()


def test_placeholders(lab, fixtures):
    pane = lab.view("placeholders", os.path.join(fixtures, "table.html"))
    screen = pane.wait("the viewer draws the page", lambda s: len(s.rows) == ROWS - 1)
    if "_G" in screen.text:
        fail("the capture holds raw graphics commands: %r" % screen.text[:200])
    for index, (image, row, cells) in enumerate(screen.rows):
        if (row, cells) != (index, COLUMNS):
            fail("line %d shows image row %d in %d cells" % (index, row, cells))
    if len({image for image, _, _ in screen.rows}) != 1:
        fail("the first screen uses more than one image")
    if not screen.status.startswith("table.html  0%"):
        fail("status line is %r" % screen.status)
    return pane, screen


def test_scroll(pane, first):
    pane.key("j")
    moved = pane.wait("j scrolls three rows", lambda s: s.rows and s.rows[0][1] == 3)
    if moved.rows == first.rows:
        fail("the placeholder rows did not change after j")
    # The last three lines now come from the next tile.
    if moved.rows[-1][0] == moved.rows[0][0] or moved.rows[-1][1] != 2:
        fail("the bottom of the pane does not show the second tile: %r" % (moved.rows[-4:],))
    pane.key("k")
    pane.wait("k scrolls back", lambda s: s.rows == first.rows)
    pane.key("shift+g")
    bottom = pane.wait("G goes to the bottom", lambda s: s.status.startswith("table.html  100%"))
    # 3000 pixels are 188 rows of 16 pixels. The pane holds 29, so the last
    # screen starts at page row 159, which is row 14 of the sixth tile.
    if bottom.rows[0][1] != 159 % (ROWS - 1) or len(bottom.rows) != ROWS - 1:
        fail("the bottom screen starts at image row %d" % bottom.rows[0][1])
    pane.key("g")
    pane.wait("g goes to the top", lambda s: s.rows and s.rows[0][1] == 0 and s.status.startswith("table.html  0%"))
    pane.key("space")
    pane.wait("space scrolls one page", lambda s: s.rows and s.rows[0][1] == ROWS - 3)
    pane.key("b")
    pane.wait("b scrolls one page back", lambda s: s.rows and s.rows[0][1] == 0)
    pane.wheel(1)
    pane.wait("the wheel scrolls down", lambda s: s.rows and s.rows[0][1] == 3)
    pane.wheel(-1)
    pane.wait("the wheel scrolls up", lambda s: s.rows and s.rows[0][1] == 0)
    pane.key("down")
    pane.wait("the down arrow scrolls", lambda s: s.rows and s.rows[0][1] == 3)
    pane.key("up")
    pane.wait("the up arrow scrolls", lambda s: s.rows and s.rows[0][1] == 0)


def test_zoom(pane):
    pane.key("shift+g")
    pane.wait("G goes to the bottom", lambda s: s.rows and s.rows[0][1] == 159 % (ROWS - 1))
    # At 125% the page is 3750 pixels, or 235 rows. Page row 159 shows the
    # CSS position 2544, which is then at row 198. 198 = 6 * 29 + 24.
    pane.key("shift+=")
    pane.wait("+ zooms in", lambda s: "zoom 125%" in s.status and s.rows and s.rows[0][1] == 24)
    pane.key("-")
    # Row 198 shows the CSS position 2534, which is in row 158 at 100%.
    pane.wait("- zooms out", lambda s: "zoom" not in s.status and s.rows and s.rows[0][1] == 158 % (ROWS - 1))
    pane.key("-")
    pane.wait("- zooms out again", lambda s: "zoom 80%" in s.status)
    pane.key("0")
    pane.wait("0 resets the zoom", lambda s: "zoom" not in s.status)
    pane.key("g")
    pane.wait("g goes to the top", lambda s: s.rows and s.rows[0][1] == 0)


def test_find(pane):
    before = pane.screen()
    pane.key("/")
    pane.wait("/ opens the find line", lambda s: s.status.startswith("/"))
    pane.type("TOTALx")
    pane.key("backspace")
    pane.type("s")
    pane.wait("the find line shows the text", lambda s: s.status.startswith("/TOTALs"))
    pane.key("enter")
    # The first match is the link at 200 pixels: row 12, less a margin of 3.
    first = pane.wait("Enter finds the first match", lambda s: "/TOTALs 1 of 2" in s.status and s.rows and s.rows[0][1] == 9)
    if {image for image, _, _ in first.rows} & {image for image, _, _ in before.rows}:
        fail("the pane shows pictures from before the find marks")
    pane.key("n")
    # The second match is the heading at 2400 pixels: row 150, less 3, is
    # row 2 of the sixth tile.
    pane.wait("n goes to the next match", lambda s: "/TOTALs 2 of 2" in s.status and s.rows and s.rows[0][1] == 147 % (ROWS - 1))
    pane.key("n")
    pane.wait("n wraps to the first match", lambda s: "/TOTALs 1 of 2" in s.status and s.rows and s.rows[0][1] == 9)
    pane.key("shift+n")
    pane.wait("N goes to the previous match", lambda s: "/TOTALs 2 of 2" in s.status)
    pane.key("esc")
    pane.wait("Escape removes the marks", lambda s: "/TOTALs" not in s.status)
    pane.key("/")
    pane.type("zebra")
    pane.key("enter")
    pane.wait("a text that is absent", lambda s: "no match" in s.status)
    pane.key("/")
    pane.key("esc")
    pane.wait("Escape leaves the find line", lambda s: s.status.startswith("table.html"))
    pane.key("g")
    pane.wait("g goes to the top", lambda s: s.rows and s.rows[0][1] == 0)


def test_links(pane):
    # The link to #section is a box at 200 to 248 pixels. Cell row 13 is
    # the pixels 208 to 224. The target is at 2400 pixels, which is page
    # row 150: row 5 of the sixth tile.
    pane.click(5, 13)
    pane.wait("a click on a link to #section scrolls", lambda s: s.rows and s.rows[0][1] == 150 % (ROWS - 1) and "94%" in s.status)
    pane.key("g")
    pane.wait("g goes to the top", lambda s: s.rows and s.rows[0][1] == 0)
    # A click beside the link does nothing.
    pane.click(60, 13)
    time.sleep(0.4)
    if pane.screen().rows[0][1] != 0:
        fail("a click on empty space moved the page")
    # The link to other.html#notes is at 700 pixels. Scroll 30 rows down,
    # so that it is at cell row 14. Its target is at 1200 pixels, row 75.
    for _ in range(10):
        pane.key("j")
    pane.wait("j scrolls ten times", lambda s: s.rows and s.rows[0][1] == 30 % (ROWS - 1))
    pane.click(5, 14)
    pane.wait("a click on a link to a local file loads it", lambda s: s.status.startswith("other.html") and s.rows and s.rows[0][1] == 75 % (ROWS - 1))
    # The link back is at 1300 pixels: 100 pixels below the top, cell row 6.
    pane.click(5, 6)
    pane.wait("a link with no fragment opens the top of the file", lambda s: s.status.startswith("table.html  0%") and s.rows and s.rows[0][1] == 0)


def shorter(source, height):
    """The fixture page, cut to `height` pixels: each box that is lower
    moves up to 100 pixels from the top."""
    source = source.replace("height: 3000px", "height: %dpx" % height)
    return re.sub(r"top: (\d+)px", lambda m: m[0] if int(m[1]) + 150 <= height else "top: 100px", source)


def test_reload(lab, fixtures):
    """A change of the file on disk shows in the pane within 2 seconds."""
    page = os.path.join(lab.root, "live.html")
    with open(os.path.join(fixtures, "table.html"), encoding="utf-8") as handle:
        source = handle.read()
    with open(page, "w", encoding="utf-8") as handle:
        handle.write(source)
    pane = lab.view("reload", page)
    pane.wait("the viewer draws the page", lambda s: len(s.rows) == ROWS - 1)
    pane.key("shift+g")
    before = pane.wait("G goes to the bottom", lambda s: s.rows and s.rows[0][1] == 159 % (ROWS - 1))
    # A page of 1000 pixels is 63 rows. The last screen then starts at row
    # 34, which is row 5 of the second tile.
    with open(page, "w", encoding="utf-8") as handle:
        handle.write(shorter(source, 1000))
    started = time.time()
    after = pane.wait("the pane shows the changed file", lambda s: s.rows and s.rows[0][1] == 5, seconds=2.0)
    took = time.time() - started
    if took >= 2.0:
        fail("the repaint took %.2f seconds" % took)
    if {image for image, _, _ in after.rows} & {image for image, _, _ in before.rows}:
        fail("the pane still shows pictures of the old file")
    if "reloaded" not in after.status:
        fail("status line after a reload is %r" % after.status)

    # r loads the file again and keeps the scroll position.
    pane.key("j")
    pane.wait("a key clears the note", lambda s: "reloaded" not in s.status)
    pane.key("r")
    again = pane.wait("r reloads", lambda s: "reloaded" in s.status)
    if again.rows[0][1] != 5:
        fail("r moved the page to image row %d" % again.rows[0][1])

    # A program that saves by rename replaces the file. The viewer follows.
    spare = page + ".new"
    with open(spare, "w", encoding="utf-8") as handle:
        handle.write(shorter(source, 464))
    os.replace(spare, page)
    pane.wait("the pane shows the replaced file", lambda s: len(s.rows) == ROWS - 1 and "all" in s.status, seconds=2.0)
    test_quit(pane)


def test_page_changes(lab):
    """A page that changes itself with a script is drawn again."""
    page = os.path.join(lab.root, "grow.html")
    with open(page, "w", encoding="utf-8") as handle:
        handle.write("<!doctype html><body style='margin:0'><div id='box' style='height:160px'></div>"
                     "<script>setTimeout(() => { document.getElementById('box').style.height = '1600px'; }, 800)</script>")
    pane = lab.view("grow", page)
    pane.wait("the short page shows", lambda s: len(s.rows) == ROWS - 1 and "all" in s.status, seconds=0.7)
    pane.wait("the page grows", lambda s: len(s.rows) == ROWS - 1 and "0%" in s.status, seconds=3.0)
    test_quit(pane)


def blocks_of(lab, session):
    view = lab.api("session.view", {"session_id": session})
    return [block["block_id"] for window in view["windows"] for layer in window["layers"] for block in layer["blocks"]]


def test_action(lab, fixtures):
    """The html_open action that setup installed opens a split with the viewer."""
    listed = lab.call("actions")
    if "html_open" not in listed:
        fail("the server does not offer html_open: %r" % listed[:300])
    if "html_open" in lab.call("keymap", check=False):
        fail("setup bound a key to html_open")
    # A pane that only waits. Its directory is the fixture directory.
    created = json.loads(lab.call("new", "action", "--shell=none", "--cwd", fixtures, "--json", "--", "/bin/cat"))
    session, anchor = created["session_id"], created["initial_windows"][0]["block_ids"][0]
    Pane(lab, session, anchor)

    def run_action(path):
        done = subprocess.run([lab.rex, "-S", lab.socket, "--autostart=false", "do", "html_open", "-s", session, "-b", anchor,
                               "--args", json.dumps({"path": path}), "--json"],
                              capture_output=True, text=True, timeout=30, env=lab.env)
        return done

    done = run_action(os.path.join(fixtures, "table.html"))
    if done.returncode != 0:
        fail("html_open failed: %s" % done.stderr.strip())
    opened = [block for block in blocks_of(lab, session) if block != anchor]
    if len(opened) != 1 or opened[0] not in done.stdout:
        fail("html_open made the blocks %r and printed %r" % (opened, done.stdout))
    pane = Pane(lab, session, opened[0])
    pane.wait("the action shows the page", lambda s: len(s.rows) == ROWS - 1 and s.status.startswith("table.html"))
    test_quit(pane)

    # A relative path starts at the directory of the pane.
    done = run_action("other.html")
    if done.returncode != 0:
        fail("html_open with a relative path failed: %s" % done.stderr.strip())
    opened = [block for block in blocks_of(lab, session) if block != anchor]
    pane = Pane(lab, session, opened[0])
    pane.wait("the action shows the relative file", lambda s: s.status.startswith("other.html"))
    test_quit(pane)

    done = run_action(os.path.join(fixtures, "missing.html"))
    if done.returncode == 0 or "there is no file" not in done.stderr:
        fail("html_open with a missing file gave %r %r" % (done.returncode, done.stderr))
    if [block for block in blocks_of(lab, session) if block != anchor]:
        fail("html_open opened a pane for a missing file")


def test_open(lab, fixtures):
    """In a Rex pane, rex-html open shows the page in a split beside it."""
    created = json.loads(lab.call("new", "open", "--shell=none", "--keep-open", "--cwd", fixtures, "--json", "--",
                                  lab.exe, "open", "table.html"))
    session, first = created["session_id"], created["initial_windows"][0]["block_ids"][0]
    Pane(lab, session, first)
    deadline = time.time() + 10
    while len(blocks_of(lab, session)) < 2:
        if time.time() > deadline:
            fail("rex-html open made no split. The pane shows %r" % lab.call("capture", "-s", session, "-b", first, check=False))
        time.sleep(0.1)
    said = lab.call("capture", "-s", session, "-b", first)
    if "Opened " + os.path.join(fixtures, "table.html") + " in a split" not in said.replace("\n", ""):
        fail("rex-html open printed %r" % said)
    pane = Pane(lab, session, [block for block in blocks_of(lab, session) if block != first][0])
    pane.wait("open shows the page", lambda s: len(s.rows) == ROWS - 1 and s.status.startswith("table.html"))
    test_quit(pane)


def test_quit(pane):
    pane.key("q")
    deadline = time.time() + 5
    while not pane.closed():
        if time.time() > deadline:
            fail("q did not close the viewer")
        time.sleep(0.1)


def main():
    exe, fixtures = os.path.abspath(sys.argv[1]), os.path.abspath(sys.argv[2])
    lab = Lab(exe)
    try:
        lab.setup()
        lab.start()
        pane, first = test_placeholders(lab, fixtures)
        test_scroll(pane, first)
        test_zoom(pane)
        test_find(pane)
        test_links(pane)
        test_quit(pane)
        test_reload(lab, fixtures)
        test_page_changes(lab)
        test_action(lab, fixtures)
        test_open(lab, fixtures)
    except AssertionError as error:
        sys.exit("test-rex: " + str(error))
    finally:
        lab.stop()
    print("test-rex: ok")


if __name__ == "__main__":
    main()
