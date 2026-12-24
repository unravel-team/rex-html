// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
//
// Turn the bytes that a terminal sends into events: keys, mouse reports
// and answers to queries. This file does no input or output.
const std = @import("std");

pub const Key = enum { up, down, page_up, page_down, home, end, enter, escape, backspace, interrupt };

pub const Mouse = struct {
    kind: enum { press, release, wheel_up, wheel_down, other },
    /// Column and row from 1. In pixel mode, a pixel position from 1.
    x: u32,
    y: u32,
};

pub const Event = union(enum) {
    key: Key,
    /// A printable character.
    char: u21,
    mouse: Mouse,
    /// The answer to `CSI 16 t`: the size of one cell in pixels.
    cell_size: struct { width: u16, height: u16 },
    /// The answer to the Kitty graphics query.
    graphics: bool,
    /// The answer to `CSI c`. Each terminal sends it, so it ends a probe.
    device_attributes,
    /// The answer to `CSI ? mode $ p`. `known` is false for a mode that
    /// the terminal does not have.
    mode: struct { number: u16, known: bool },
};

const esc = 0x1b;

pub const Parser = struct {
    buffer: [256]u8 = undefined,
    len: usize = 0,

    /// Add bytes from the terminal. Bytes that do not fit are dropped. A
    /// sequence longer than the buffer can only be one that we skip.
    pub fn feed(parser: *Parser, bytes: []const u8) void {
        const count = @min(bytes.len, parser.buffer.len - parser.len);
        @memcpy(parser.buffer[parser.len..][0..count], bytes[0..count]);
        parser.len += count;
    }

    /// The next event, or null when the buffer holds no complete event.
    /// With `idle`, the terminal sent nothing more for a moment. A lone
    /// escape byte is then the Escape key, not the start of a sequence.
    pub fn next(parser: *Parser, idle: bool) ?Event {
        while (parser.len != 0) {
            const step = scan(parser.buffer[0..parser.len], idle);
            if (step.used == 0) {
                // An incomplete sequence that fills the buffer cannot end.
                if (parser.len == parser.buffer.len) parser.len = 0;
                return null;
            }
            std.mem.copyForwards(u8, &parser.buffer, parser.buffer[step.used..parser.len]);
            parser.len -= step.used;
            if (step.event) |event| return event;
        }
        return null;
    }
};

/// The result of reading the start of the buffer. `used` is 0 when the
/// sequence is not complete.
const Step = struct {
    used: usize,
    event: ?Event = null,
};

fn scan(bytes: []const u8, idle: bool) Step {
    const first = bytes[0];
    if (first != esc) return plain(bytes);
    if (bytes.len == 1) return if (idle) .{ .used = 1, .event = .{ .key = .escape } } else .{ .used = 0 };
    switch (bytes[1]) {
        '[' => return csi(bytes),
        'O' => {
            if (bytes.len < 3) return .{ .used = 0 };
            return .{ .used = 3, .event = if (arrow(bytes[2])) |key| .{ .key = key } else null };
        },
        // Strings that end with ESC \ or BEL: answers and status reports.
        '_', 'P', ']', '^' => {
            const end = stringEnd(bytes) orelse return .{ .used = 0 };
            const body = bytes[2..end.body];
            if (bytes[1] == '_' and std.mem.startsWith(u8, body, "G")) {
                return .{ .used = end.next, .event = .{ .graphics = std.mem.endsWith(u8, body, ";OK") } };
            }
            return .{ .used = end.next };
        },
        // Escape, then the next key.
        esc => return .{ .used = 1, .event = .{ .key = .escape } },
        // Alt with a key. The viewer has no use for it.
        else => return .{ .used = 2 },
    }
}

fn plain(bytes: []const u8) Step {
    const first = bytes[0];
    switch (first) {
        '\r', '\n' => return .{ .used = 1, .event = .{ .key = .enter } },
        0x7f, 0x08 => return .{ .used = 1, .event = .{ .key = .backspace } },
        0x03 => return .{ .used = 1, .event = .{ .key = .interrupt } },
        else => {},
    }
    if (first < 0x20) return .{ .used = 1 };
    const len = std.unicode.utf8ByteSequenceLength(first) catch return .{ .used = 1 };
    if (bytes.len < len) return .{ .used = 0 };
    const char = std.unicode.utf8Decode(bytes[0..len]) catch return .{ .used = 1 };
    return .{ .used = len, .event = .{ .char = char } };
}

fn arrow(final: u8) ?Key {
    return switch (final) {
        'A' => .up,
        'B' => .down,
        'H' => .home,
        'F' => .end,
        else => null,
    };
}

const StringEnd = struct { body: usize, next: usize };

fn stringEnd(bytes: []const u8) ?StringEnd {
    var at: usize = 2;
    while (at < bytes.len) : (at += 1) {
        if (bytes[at] == 0x07) return .{ .body = at, .next = at + 1 };
        if (bytes[at] == esc and at + 1 < bytes.len and bytes[at + 1] == '\\') return .{ .body = at, .next = at + 2 };
    }
    return null;
}

/// A control sequence: ESC [, parameter bytes, then one final byte.
fn csi(bytes: []const u8) Step {
    var end: usize = 2;
    while (end < bytes.len and bytes[end] >= 0x20 and bytes[end] < 0x40) end += 1;
    if (end == bytes.len) return .{ .used = 0 };
    const final = bytes[end];
    const params = bytes[2..end];
    const used = end + 1;
    var numbers: [4]u32 = @splat(0);
    var count: usize = 0;
    var fields = std.mem.tokenizeAny(u8, params, ";<?$");
    while (fields.next()) |field| {
        if (count == numbers.len) break;
        numbers[count] = std.fmt.parseInt(u32, field, 10) catch 0;
        count += 1;
    }
    const event: ?Event = switch (final) {
        'M', 'm' => if (std.mem.startsWith(u8, params, "<") and count == 3) .{ .mouse = .{
            .kind = mouseKind(numbers[0], final == 'M'),
            .x = numbers[1],
            .y = numbers[2],
        } } else null,
        '~' => switch (numbers[0]) {
            1, 7 => .{ .key = .home },
            4, 8 => .{ .key = .end },
            5 => .{ .key = .page_up },
            6 => .{ .key = .page_down },
            else => null,
        },
        't' => if (count == 3 and numbers[0] == 6) .{ .cell_size = .{
            .width = std.math.cast(u16, numbers[2]) orelse 0,
            .height = std.math.cast(u16, numbers[1]) orelse 0,
        } } else null,
        'c' => if (std.mem.startsWith(u8, params, "?")) .device_attributes else null,
        'y' => if (std.mem.startsWith(u8, params, "?") and std.mem.endsWith(u8, params, "$") and count == 2) .{ .mode = .{
            .number = std.math.cast(u16, numbers[0]) orelse 0,
            .known = numbers[1] == 1 or numbers[1] == 2,
        } } else null,
        else => if (params.len == 0) (if (arrow(final)) |key| Event{ .key = key } else null) else null,
    };
    return .{ .used = used, .event = event };
}

fn mouseKind(button: u32, pressed: bool) @FieldType(Mouse, "kind") {
    // Bit 6 marks the wheel. Bit 5 marks movement. Bits 0 and 1 name the button.
    if (button & 64 != 0) return if (button & 3 == 0) .wheel_up else if (button & 3 == 1) .wheel_down else .other;
    if (button & 32 != 0 or button & 3 != 0) return .other;
    return if (pressed) .press else .release;
}

fn expectEvents(expected: []const Event, bytes: []const u8) !void {
    var parser: Parser = .{};
    parser.feed(bytes);
    for (expected) |event| try std.testing.expectEqualDeep(event, parser.next(true));
    try std.testing.expectEqual(null, parser.next(true));
}

test "letters, control keys and UTF-8 characters" {
    try expectEvents(&.{ .{ .char = 'j' }, .{ .char = 'G' }, .{ .char = '/' }, .{ .char = ' ' } }, "jG/ ");
    try expectEvents(&.{ .{ .key = .enter }, .{ .key = .backspace }, .{ .key = .interrupt } }, "\r\x7f\x03");
    try expectEvents(&.{ .{ .char = 0xe9 }, .{ .char = 0x1F600 } }, "\xc3\xa9\xf0\x9f\x98\x80");
    try expectEvents(&.{.{ .char = 'q' }}, "\x01\xffq");
}

test "arrows and paging keys in both cursor modes" {
    try expectEvents(&.{ .{ .key = .up }, .{ .key = .down }, .{ .key = .home }, .{ .key = .end } }, "\x1b[A\x1b[B\x1b[H\x1b[F");
    try expectEvents(&.{ .{ .key = .up }, .{ .key = .down } }, "\x1bOA\x1bOB");
    try expectEvents(&.{ .{ .key = .page_up }, .{ .key = .page_down }, .{ .key = .home }, .{ .key = .end } }, "\x1b[5~\x1b[6~\x1b[1~\x1b[4~");
    try expectEvents(&.{.{ .char = 'k' }}, "\x1b[C\x1b[1;5A\x1bxk");
}

test "mouse reports: press, release, wheel and movement" {
    try expectEvents(&.{.{ .mouse = .{ .kind = .press, .x = 12, .y = 7 } }}, "\x1b[<0;12;7M");
    try expectEvents(&.{.{ .mouse = .{ .kind = .release, .x = 12, .y = 7 } }}, "\x1b[<0;12;7m");
    try expectEvents(&.{ .{ .mouse = .{ .kind = .wheel_up, .x = 1, .y = 1 } }, .{ .mouse = .{ .kind = .wheel_down, .x = 900, .y = 450 } } }, "\x1b[<64;1;1M\x1b[<65;900;450M");
    try expectEvents(&.{ .{ .mouse = .{ .kind = .other, .x = 3, .y = 3 } }, .{ .mouse = .{ .kind = .other, .x = 3, .y = 3 } } }, "\x1b[<2;3;3M\x1b[<35;3;3M");
}

test "answers to the start-up queries" {
    try expectEvents(
        &.{ .{ .graphics = true }, .{ .cell_size = .{ .width = 8, .height = 16 } }, .{ .mode = .{ .number = 1016, .known = true } }, .device_attributes },
        "\x1b_Gi=31;OK\x1b\\\x1b[6;16;8t\x1b[?1016;2$y\x1b[?62;22c",
    );
    try expectEvents(&.{ .{ .graphics = false }, .{ .mode = .{ .number = 1016, .known = false } } }, "\x1b_Gi=31;EINVAL: bad\x1b\\\x1b[?1016;0$y");
    try expectEvents(&.{.{ .char = 'x' }}, "\x1bP>|rex 1.1.0\x1b\\\x1b]11;rgb:0/0/0\x07x");
}

test "a sequence that arrives in two parts waits for its end" {
    var parser: Parser = .{};
    parser.feed("\x1b[<0;1");
    try std.testing.expectEqual(null, parser.next(false));
    try std.testing.expectEqual(null, parser.next(true));
    parser.feed("2;7Mj");
    try std.testing.expectEqualDeep(Event{ .mouse = .{ .kind = .press, .x = 12, .y = 7 } }, parser.next(false));
    try std.testing.expectEqualDeep(Event{ .char = 'j' }, parser.next(false));
}

test "a lone escape byte is the Escape key only when the terminal is idle" {
    var parser: Parser = .{};
    parser.feed("\x1b");
    try std.testing.expectEqual(null, parser.next(false));
    try std.testing.expectEqualDeep(Event{ .key = .escape }, parser.next(true));
    parser.feed("\x1b\x1b[A");
    try std.testing.expectEqualDeep(Event{ .key = .escape }, parser.next(false));
    try std.testing.expectEqualDeep(Event{ .key = .up }, parser.next(false));
}

test "a sequence with no end does not block the parser" {
    var parser: Parser = .{};
    for (0..40) |_| parser.feed("\x1b]0;a title with no end ");
    try std.testing.expectEqual(null, parser.next(false));
    parser.feed("q");
    try std.testing.expectEqualDeep(Event{ .char = 'q' }, parser.next(false));
}
