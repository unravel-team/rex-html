// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
//
// Kitty graphics protocol output: image transfer, Unicode placeholders and
// image removal. The protocol is at
// https://sw.kovidgoyal.net/kitty/graphics-protocol/
//
// A placeholder is the character U+10EEEE. The terminal draws one cell of
// an image in its place. The text color of the cell carries the image ID.
// Two combining marks carry the row and the column of the image cell.
const std = @import("std");
const Writer = std.Io.Writer;

/// The marks that stand for the numbers 0 to 296. The protocol derives the
/// list from UnicodeData.txt of Unicode 6.0.0. See NOTICE.
pub const diacritics = [_]u21{
    0x0305,  0x030D,  0x030E,  0x0310,  0x0312,  0x033D,  0x033E,  0x033F,  0x0346,  0x034A,  0x034B,
    0x034C,  0x0350,  0x0351,  0x0352,  0x0357,  0x035B,  0x0363,  0x0364,  0x0365,  0x0366,  0x0367,
    0x0368,  0x0369,  0x036A,  0x036B,  0x036C,  0x036D,  0x036E,  0x036F,  0x0483,  0x0484,  0x0485,
    0x0486,  0x0487,  0x0592,  0x0593,  0x0594,  0x0595,  0x0597,  0x0598,  0x0599,  0x059C,  0x059D,
    0x059E,  0x059F,  0x05A0,  0x05A1,  0x05A8,  0x05A9,  0x05AB,  0x05AC,  0x05AF,  0x05C4,  0x0610,
    0x0611,  0x0612,  0x0613,  0x0614,  0x0615,  0x0616,  0x0617,  0x0657,  0x0658,  0x0659,  0x065A,
    0x065B,  0x065D,  0x065E,  0x06D6,  0x06D7,  0x06D8,  0x06D9,  0x06DA,  0x06DB,  0x06DC,  0x06DF,
    0x06E0,  0x06E1,  0x06E2,  0x06E4,  0x06E7,  0x06E8,  0x06EB,  0x06EC,  0x0730,  0x0732,  0x0733,
    0x0735,  0x0736,  0x073A,  0x073D,  0x073F,  0x0740,  0x0741,  0x0743,  0x0745,  0x0747,  0x0749,
    0x074A,  0x07EB,  0x07EC,  0x07ED,  0x07EE,  0x07EF,  0x07F0,  0x07F1,  0x07F3,  0x0816,  0x0817,
    0x0818,  0x0819,  0x081B,  0x081C,  0x081D,  0x081E,  0x081F,  0x0820,  0x0821,  0x0822,  0x0823,
    0x0825,  0x0826,  0x0827,  0x0829,  0x082A,  0x082B,  0x082C,  0x082D,  0x0951,  0x0953,  0x0954,
    0x0F82,  0x0F83,  0x0F86,  0x0F87,  0x135D,  0x135E,  0x135F,  0x17DD,  0x193A,  0x1A17,  0x1A75,
    0x1A76,  0x1A77,  0x1A78,  0x1A79,  0x1A7A,  0x1A7B,  0x1A7C,  0x1B6B,  0x1B6D,  0x1B6E,  0x1B6F,
    0x1B70,  0x1B71,  0x1B72,  0x1B73,  0x1CD0,  0x1CD1,  0x1CD2,  0x1CDA,  0x1CDB,  0x1CE0,  0x1DC0,
    0x1DC1,  0x1DC3,  0x1DC4,  0x1DC5,  0x1DC6,  0x1DC7,  0x1DC8,  0x1DC9,  0x1DCB,  0x1DCC,  0x1DD1,
    0x1DD2,  0x1DD3,  0x1DD4,  0x1DD5,  0x1DD6,  0x1DD7,  0x1DD8,  0x1DD9,  0x1DDA,  0x1DDB,  0x1DDC,
    0x1DDD,  0x1DDE,  0x1DDF,  0x1DE0,  0x1DE1,  0x1DE2,  0x1DE3,  0x1DE4,  0x1DE5,  0x1DE6,  0x1DFE,
    0x20D0,  0x20D1,  0x20D4,  0x20D5,  0x20D6,  0x20D7,  0x20DB,  0x20DC,  0x20E1,  0x20E7,  0x20E9,
    0x20F0,  0x2CEF,  0x2CF0,  0x2CF1,  0x2DE0,  0x2DE1,  0x2DE2,  0x2DE3,  0x2DE4,  0x2DE5,  0x2DE6,
    0x2DE7,  0x2DE8,  0x2DE9,  0x2DEA,  0x2DEB,  0x2DEC,  0x2DED,  0x2DEE,  0x2DEF,  0x2DF0,  0x2DF1,
    0x2DF2,  0x2DF3,  0x2DF4,  0x2DF5,  0x2DF6,  0x2DF7,  0x2DF8,  0x2DF9,  0x2DFA,  0x2DFB,  0x2DFC,
    0x2DFD,  0x2DFE,  0x2DFF,  0xA66F,  0xA67C,  0xA67D,  0xA6F0,  0xA6F1,  0xA8E0,  0xA8E1,  0xA8E2,
    0xA8E3,  0xA8E4,  0xA8E5,  0xA8E6,  0xA8E7,  0xA8E8,  0xA8E9,  0xA8EA,  0xA8EB,  0xA8EC,  0xA8ED,
    0xA8EE,  0xA8EF,  0xA8F0,  0xA8F1,  0xAAB0,  0xAAB2,  0xAAB3,  0xAAB7,  0xAAB8,  0xAABE,  0xAABF,
    0xAAC1,  0xFE20,  0xFE21,  0xFE22,  0xFE23,  0xFE24,  0xFE25,  0xFE26,  0x10A0F, 0x10A38, 0x1D185,
    0x1D186, 0x1D187, 0x1D188, 0x1D189, 0x1D1AA, 0x1D1AB, 0x1D1AC, 0x1D1AD, 0x1D242, 0x1D243, 0x1D244,
};

/// The largest row or column count of one image, because each count needs
/// one mark from the list.
pub const max_cells = diacritics.len;

pub const placeholder: u21 = 0x10EEEE;

/// Base64 text travels in pieces of this size at most.
const chunk_bytes = 4096;

const esc = "\x1b";

/// Ask the terminal if it knows the protocol. A terminal that does answers
/// `ESC _ G i=31;OK ESC \`.
pub const query = esc ++ "_Gi=31,s=1,v=1,a=q,t=d,f=24;AAAA" ++ esc ++ "\\";

/// The reply to `query` from a terminal that knows the protocol.
pub const query_ok = esc ++ "_Gi=31;OK";

/// Send a PNG and make a virtual placement of `columns` by `rows` cells.
/// A virtual placement draws nothing. Placeholder cells draw the image.
/// `q=2` tells the terminal to send no reply.
pub fn transmit(w: *Writer, id: u24, png: []const u8, columns: usize, rows: usize) Writer.Error!void {
    std.debug.assert(id != 0 and columns <= max_cells and rows <= max_cells);
    const encoder = std.base64.standard.Encoder;
    // 3 bytes become 4 characters, so each piece but the last is full.
    const raw_chunk = chunk_bytes / 4 * 3;
    var rest = png;
    var first = true;
    while (first or rest.len != 0) {
        const piece = rest[0..@min(rest.len, raw_chunk)];
        rest = rest[piece.len..];
        try w.writeAll(esc ++ "_G");
        if (first) try w.print("a=T,U=1,f=100,t=d,q=2,i={d},c={d},r={d},", .{ id, columns, rows });
        try w.print("m={d};", .{@intFromBool(rest.len != 0)});
        try encoder.encodeWriter(w, piece);
        try w.writeAll(esc ++ "\\");
        first = false;
    }
}

/// Remove an image and free its data in the terminal.
pub fn delete(w: *Writer, id: u24) Writer.Error!void {
    try w.print(esc ++ "_Ga=d,d=I,q=2,i={d}" ++ esc ++ "\\", .{id});
}

/// Write `columns` placeholder cells that show row `row` of image `id`.
/// The first cell names the row and column 0. Each next cell takes the
/// same row and the next column, as the protocol defines.
pub fn row(w: *Writer, id: u24, image_row: usize, columns: usize) Writer.Error!void {
    std.debug.assert(image_row < max_cells and columns <= max_cells);
    try w.print(esc ++ "[38;2;{d};{d};{d}m", .{ id >> 16, (id >> 8) & 0xff, id & 0xff });
    for (0..columns) |column| {
        try writeCodepoint(w, placeholder);
        if (column == 0) {
            try writeCodepoint(w, diacritics[image_row]);
            try writeCodepoint(w, diacritics[0]);
        }
    }
    try w.writeAll(esc ++ "[39m");
}

fn writeCodepoint(w: *Writer, codepoint: u21) Writer.Error!void {
    var buffer: [4]u8 = undefined;
    const len = std.unicode.utf8Encode(codepoint, &buffer) catch unreachable;
    try w.writeAll(buffer[0..len]);
}

test "transmit sends one PNG in base64 pieces with one header" {
    var out: Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    var png: [7000]u8 = undefined;
    for (&png, 0..) |*byte, i| byte.* = @truncate(i * 7);
    try transmit(&out.writer, 0x010203, &png, 80, 24);
    const text = out.written();

    var decoded: std.ArrayList(u8) = .empty;
    defer decoded.deinit(std.testing.allocator);
    var pieces = std.mem.splitSequence(u8, text, esc ++ "\\");
    var count: usize = 0;
    while (pieces.next()) |piece| {
        if (piece.len == 0) continue;
        try std.testing.expect(std.mem.startsWith(u8, piece, esc ++ "_G"));
        const split = std.mem.indexOfScalar(u8, piece, ';').?;
        const keys = piece[3..split];
        const data = piece[split + 1 ..];
        try std.testing.expect(data.len <= chunk_bytes);
        if (count == 0) {
            try std.testing.expectEqualStrings("a=T,U=1,f=100,t=d,q=2,i=66051,c=80,r=24,m=1", keys);
        } else if (pieces.peek().?.len != 0) {
            try std.testing.expectEqualStrings("m=1", keys);
            try std.testing.expectEqual(0, data.len % 4);
        } else {
            try std.testing.expectEqualStrings("m=0", keys);
        }
        const decoder = std.base64.standard.Decoder;
        const start = decoded.items.len;
        try decoded.resize(std.testing.allocator, start + try decoder.calcSizeForSlice(data));
        try decoder.decode(decoded.items[start..], data);
        count += 1;
    }
    try std.testing.expectEqual(3, count);
    try std.testing.expectEqualSlices(u8, &png, decoded.items);
}

test "a small PNG travels in one final piece" {
    var out: Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try transmit(&out.writer, 5, "abc", 2, 1);
    try std.testing.expectEqualStrings(esc ++ "_Ga=T,U=1,f=100,t=d,q=2,i=5,c=2,r=1,m=0;YWJj" ++ esc ++ "\\", out.written());
}

test "row writes the image ID as a color and marks only the first cell" {
    var out: Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try row(&out.writer, 0x0102ff, 1, 3);
    // U+10EEEE is F4 8E BB AE. Row 1 is U+030D. Column 0 is U+0305.
    try std.testing.expectEqualStrings(
        esc ++ "[38;2;1;2;255m" ++ "\xf4\x8e\xbb\xae\xcc\x8d\xcc\x85" ++ "\xf4\x8e\xbb\xae" ++ "\xf4\x8e\xbb\xae" ++ esc ++ "[39m",
        out.written(),
    );
}

test "delete names the image and frees its data" {
    var out: Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try delete(&out.writer, 9);
    try std.testing.expectEqualStrings(esc ++ "_Ga=d,d=I,q=2,i=9" ++ esc ++ "\\", out.written());
}

test "the mark list holds the 297 numbers of the protocol" {
    try std.testing.expectEqual(297, diacritics.len);
    try std.testing.expectEqual(0x0305, diacritics[0]);
    try std.testing.expectEqual(0x030D, diacritics[1]);
    try std.testing.expectEqual(0x1D244, diacritics[296]);
}
