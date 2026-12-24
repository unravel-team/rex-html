// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
//
// The terminal of the viewer: raw mode, reads with a time limit, writes
// and signals.
const std = @import("std");
const posix = std.posix;

var resized = std.atomic.Value(bool).init(false);
var stopped = std.atomic.Value(bool).init(false);

fn onResize(_: posix.SIG) callconv(.c) void {
    resized.store(true, .monotonic);
}

fn onStop(_: posix.SIG) callconv(.c) void {
    stopped.store(true, .monotonic);
}

pub const Size = struct {
    columns: u16,
    rows: u16,
    /// The size of one cell in pixels, or 0 when the terminal does not say.
    cell_width: u16,
    cell_height: u16,
};

pub const Terminal = struct {
    saved: posix.termios,

    const in: posix.fd_t = 0;
    const out: posix.fd_t = 1;

    /// Put the terminal in raw mode: each key arrives at once, with no
    /// echo. Fails when standard input or output is not a terminal.
    pub fn enter() error{NotATerminal}!Terminal {
        if (std.c.isatty(in) == 0 or std.c.isatty(out) == 0) return error.NotATerminal;
        const saved = posix.tcgetattr(in) catch return error.NotATerminal;
        var raw = saved;
        raw.iflag.BRKINT = false;
        raw.iflag.ICRNL = false;
        raw.iflag.INPCK = false;
        raw.iflag.ISTRIP = false;
        raw.iflag.IXON = false;
        raw.oflag.OPOST = false;
        raw.cflag.CSIZE = .CS8;
        raw.lflag.ECHO = false;
        raw.lflag.ICANON = false;
        raw.lflag.IEXTEN = false;
        raw.lflag.ISIG = false;
        raw.cc[@backingInt(posix.V.MIN)] = 1;
        raw.cc[@backingInt(posix.V.TIME)] = 0;
        posix.tcsetattr(in, .FLUSH, raw) catch return error.NotATerminal;

        const empty = posix.sigemptyset();
        posix.sigaction(.WINCH, &.{ .handler = .{ .handler = onResize }, .mask = empty, .flags = 0 }, null);
        for ([_]posix.SIG{ .TERM, .HUP, .INT }) |signal| {
            posix.sigaction(signal, &.{ .handler = .{ .handler = onStop }, .mask = empty, .flags = 0 }, null);
        }
        return .{ .saved = saved };
    }

    pub fn leave(terminal: *const Terminal) void {
        posix.tcsetattr(in, .FLUSH, terminal.saved) catch {};
    }

    /// True one time after each change of the terminal size.
    pub fn takeResize(_: *const Terminal) bool {
        return resized.swap(false, .monotonic);
    }

    /// True after a signal that asks the program to end.
    pub fn shouldStop(_: *const Terminal) bool {
        return stopped.load(.monotonic);
    }

    pub fn size(_: *const Terminal) Size {
        var ws: posix.winsize = .{ .row = 0, .col = 0, .xpixel = 0, .ypixel = 0 };
        _ = std.c.ioctl(out, std.c.T.IOCGWINSZ, &ws);
        const columns = if (ws.col == 0) 80 else ws.col;
        const rows = if (ws.row == 0) 24 else ws.row;
        return .{
            .columns = columns,
            .rows = rows,
            .cell_width = ws.xpixel / columns,
            .cell_height = ws.ypixel / rows,
        };
    }

    /// Wait up to `timeout_ms` for input. Returns the bytes read, or an
    /// empty slice when the time ends first.
    pub fn read(_: *const Terminal, buffer: []u8, timeout_ms: i32) error{Closed}![]u8 {
        var fds = [_]posix.pollfd{.{ .fd = in, .events = posix.POLL.IN, .revents = 0 }};
        const ready = posix.poll(&fds, timeout_ms) catch return error.Closed;
        if (ready == 0) return buffer[0..0];
        const count = posix.read(in, buffer) catch return error.Closed;
        if (count == 0) return error.Closed;
        return buffer[0..count];
    }

    /// Write all the bytes. A pane on another machine can be slow, so
    /// wait when the terminal cannot take more.
    pub fn write(_: *const Terminal, bytes: []const u8) error{Closed}!void {
        var rest = bytes;
        while (rest.len != 0) {
            const count = std.c.write(out, rest.ptr, rest.len);
            if (count > 0) {
                rest = rest[@intCast(count)..];
                continue;
            }
            switch (posix.errno(count)) {
                .INTR => {},
                .AGAIN => {
                    var fds = [_]posix.pollfd{.{ .fd = out, .events = posix.POLL.OUT, .revents = 0 }};
                    _ = posix.poll(&fds, 1000) catch return error.Closed;
                },
                else => return error.Closed,
            }
        }
    }
};
