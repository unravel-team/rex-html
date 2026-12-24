// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
//
// The interactive viewer. The page is cut into tiles. Each tile is one
// picture as tall as the pane. The pane shows rows of placeholder cells
// that point into the tiles, so a scroll step writes only text.
const std = @import("std");
const input = @import("input.zig");
const kitty = @import("kitty.zig");
const render = @import("render.zig");
const term = @import("term.zig");
const Context = @import("main.zig").Context;

const Writer = std.Io.Writer;

/// Rows that `j`, `k`, the arrows and one wheel step move.
const step_rows = 3;
/// Tiles that stay in the terminal. The pane shows two at most.
const max_tiles = 6;
/// The cell size to assume when the terminal does not report one.
const default_cell = .{ .width = 8, .height = 16 };
/// A page at zoom 1 has text about as tall as a cell of this height.
const reference_cell_height = 16.0;

const no_graphics = "view needs a terminal with Kitty graphics. ";

pub fn run(ctx: *const Context, file: []const u8) !void {
    const path = try ctx.resolve(file);
    var terminal = term.Terminal.enter() catch
        return ctx.fail(no_graphics ++ "Standard input or output is not a terminal.", .{});
    var viewer: Viewer = .{ .ctx = ctx, .terminal = &terminal, .path = path, .out = .init(ctx.gpa) };
    defer viewer.out.deinit();
    if (!viewer.probe()) {
        terminal.leave();
        return ctx.fail(no_graphics ++ "This terminal did not answer the Kitty graphics query.", .{});
    }
    viewer.page = render.Page.open(viewer.columns * viewer.cell_width) catch {
        terminal.leave();
        return ctx.fail("cannot start WebKit", .{});
    };
    defer viewer.page.close();
    // The alternate screen keeps the shell text. Mouse mode 1000 reports
    // clicks and the wheel. Mode 1006 allows large coordinates.
    terminal.write("\x1b[?1049h\x1b[?25l\x1b[?1000h\x1b[?1006h") catch {};
    defer {
        viewer.dropTiles();
        terminal.write("\x1b[?1006l\x1b[?1000l\x1b[?25h\x1b[?1049l") catch {};
        terminal.leave();
    }
    viewer.page.load(path) catch return ctx.fail("cannot load {s}: {s}", .{ path, viewer.page.message() });
    viewer.loop() catch |err| switch (err) {
        error.WebKit => return ctx.fail("cannot draw {s}: {s}", .{ path, viewer.page.message() }),
        // The pane closed. There is no one to tell.
        error.Closed => {},
        else => return err,
    };
}

const Action = enum { none, redraw, quit };

const Viewer = struct {
    ctx: *const Context,
    terminal: *const term.Terminal,
    path: [:0]const u8,
    page: render.Page = undefined,
    parser: input.Parser = .{},
    out: Writer.Allocating,

    /// The pane size in cells, less the status line.
    columns: u32 = 80,
    rows: u32 = 23,
    cell_width: u32 = default_cell.width,
    cell_height: u32 = default_cell.height,

    /// The page height in cell rows, and the page row at the top of the pane.
    total_rows: u32 = 0,
    top: u32 = 0,

    /// Tile number to the image ID that the terminal holds for it.
    tiles: std.AutoArrayHashMapUnmanaged(u32, u24) = .empty,
    next_id: u24 = 1,

    /// Ask the terminal what it can do. False when it has no Kitty graphics.
    fn probe(v: *Viewer) bool {
        // Each terminal answers the last query, so the wait ends early.
        v.terminal.write(kitty.query ++ "\x1b[16t\x1b[c") catch return false;
        var graphics = false;
        var buffer: [128]u8 = undefined;
        var waited: u32 = 0;
        wait: while (waited < 1000) {
            const bytes = v.terminal.read(&buffer, 50) catch return false;
            if (bytes.len == 0) waited += 50;
            v.parser.feed(bytes);
            while (v.parser.next(false)) |event| switch (event) {
                .graphics => |ok| graphics = ok,
                .cell_size => |cell| v.setCell(cell.width, cell.height),
                .device_attributes => break :wait,
                else => {},
            };
        }
        v.measurePane();
        return graphics;
    }

    fn setCell(v: *Viewer, width: u32, height: u32) void {
        if (width == 0 or height == 0) return;
        v.cell_width = width;
        v.cell_height = height;
    }

    fn measurePane(v: *Viewer) void {
        const size = v.terminal.size();
        // One image holds 297 rows or columns at most. A larger pane shows
        // the page in its top left part.
        v.columns = @min(size.columns, kitty.max_cells);
        v.rows = @min(@max(size.rows, 2) - 1, kitty.max_cells);
    }

    fn loop(v: *Viewer) !void {
        try v.layout();
        try v.paint();
        var buffer: [128]u8 = undefined;
        while (true) {
            const bytes = try v.terminal.read(&buffer, 100);
            if (v.terminal.shouldStop()) return;
            v.parser.feed(bytes);
            var redraw = false;
            while (v.parser.next(bytes.len == 0)) |event| switch (try v.handle(event)) {
                .quit => return,
                .redraw => redraw = true,
                .none => {},
            };
            if (v.terminal.takeResize()) {
                // The answer arrives as a cell_size event when the font changed.
                try v.terminal.write("\x1b[16t");
                v.measurePane();
                try v.layout();
                redraw = true;
            }
            if (redraw) try v.paint();
        }
    }

    fn handle(v: *Viewer, event: input.Event) !Action {
        switch (event) {
            .char => |char| switch (char) {
                'q' => return .quit,
                'j' => return v.scrollBy(step_rows),
                'k' => return v.scrollBy(-step_rows),
                ' ' => return v.scrollBy(v.pageStep()),
                'b' => return v.scrollBy(-v.pageStep()),
                'g' => return v.scrollTo(0),
                'G' => return v.scrollTo(v.maxTop()),
                else => {},
            },
            .key => |key| switch (key) {
                .interrupt => return .quit,
                .down => return v.scrollBy(step_rows),
                .up => return v.scrollBy(-step_rows),
                .page_down => return v.scrollBy(v.pageStep()),
                .page_up => return v.scrollBy(-v.pageStep()),
                .home => return v.scrollTo(0),
                .end => return v.scrollTo(v.maxTop()),
                else => {},
            },
            .mouse => |mouse| switch (mouse.kind) {
                .wheel_down => return v.scrollBy(step_rows),
                .wheel_up => return v.scrollBy(-step_rows),
                else => {},
            },
            .cell_size => |cell| if (cell.width != v.cell_width or cell.height != v.cell_height) {
                v.setCell(cell.width, cell.height);
                try v.layout();
                return .redraw;
            },
            else => {},
        }
        return .none;
    }

    /// A page step keeps two rows of the last screen in view.
    fn pageStep(v: *const Viewer) i64 {
        return @max(1, @as(i64, v.rows) - 2);
    }

    fn maxTop(v: *const Viewer) u32 {
        return v.total_rows -| v.rows;
    }

    fn scrollBy(v: *Viewer, rows: i64) Action {
        return v.scrollTo(@intCast(std.math.clamp(@as(i64, v.top) + rows, 0, v.maxTop())));
    }

    fn scrollTo(v: *Viewer, row: u32) Action {
        const top = @min(row, v.maxTop());
        if (top == v.top) return .none;
        v.top = top;
        return .redraw;
    }

    /// Fit the page to the pane. Every tile is out of date after this.
    fn layout(v: *Viewer) !void {
        v.dropTiles();
        const zoom = @as(f64, @floatFromInt(v.cell_height)) / reference_cell_height;
        try v.page.layout(v.columns * v.cell_width, zoom);
        v.total_rows = (v.page.height + v.cell_height - 1) / v.cell_height;
        v.top = @min(v.top, v.maxTop());
    }

    fn paint(v: *Viewer) !void {
        v.out.clearRetainingCapacity();
        const w = &v.out.writer;
        // Synchronized output: the terminal shows the frame in one step.
        try w.writeAll("\x1b[?2026h");
        for (0..v.rows) |screen_row| {
            try w.print("\x1b[{d};1H\x1b[2K", .{screen_row + 1});
            const page_row = v.top + @as(u32, @intCast(screen_row));
            if (page_row >= v.total_rows) continue;
            const id = try v.tile(w, page_row / v.rows);
            try kitty.row(w, id, page_row % v.rows, v.columns);
        }
        try v.status(w);
        try w.writeAll("\x1b[?2026l");
        try v.terminal.write(v.out.written());
    }

    fn status(v: *Viewer, w: *Writer) !void {
        var buffer: [512]u8 = undefined;
        var line: Writer = .fixed(&buffer);
        const name = std.fs.path.basename(v.path);
        if (v.maxTop() == 0) {
            line.print(" {s}  all", .{name}) catch {};
        } else {
            line.print(" {s}  {d}%", .{ name, @as(u64, v.top) * 100 / v.maxTop() }) catch {};
        }
        line.writeAll("  q quit") catch {};
        const text = line.buffered();
        const width = v.terminal.size().columns;
        // The name can hold characters of several bytes. Cut by bytes only
        // where that is safe, at the start of a character.
        var end: usize = @min(text.len, width);
        while (end > 0 and end < text.len and text[end] & 0xc0 == 0x80) end -= 1;
        try w.print("\x1b[{d};1H\x1b[2K\x1b[7m{s}\x1b[0m", .{ v.rows + 1, text[0..end] });
    }

    /// The image ID of a tile. Draws and sends the tile the first time.
    fn tile(v: *Viewer, w: *Writer, number: u32) !u24 {
        if (v.tiles.get(number)) |id| return id;
        const gpa = v.ctx.gpa;
        if (v.tiles.count() >= max_tiles) try v.evict(w);
        const first_row = number * v.rows;
        const rows = @min(v.rows, v.total_rows - first_row);
        const png = try v.page.snapshot(gpa, first_row * v.cell_height, rows * v.cell_height);
        defer gpa.free(png);
        const id = v.next_id;
        v.next_id = if (id == std.math.maxInt(u24)) 1 else id + 1;
        try kitty.transmit(w, id, png, v.columns, rows);
        try v.tiles.put(gpa, number, id);
        return id;
    }

    /// Remove the tile that is farthest from the pane.
    fn evict(v: *Viewer, w: *Writer) !void {
        const here = v.top / v.rows;
        var farthest: usize = 0;
        var distance: u32 = 0;
        for (v.tiles.keys(), 0..) |number, index| {
            const away = if (number > here) number - here else here - number;
            if (away >= distance) {
                distance = away;
                farthest = index;
            }
        }
        try kitty.delete(w, v.tiles.values()[farthest]);
        v.tiles.swapRemoveAt(farthest);
    }

    /// Remove every tile from the terminal.
    fn dropTiles(v: *Viewer) void {
        var buffer: [64]u8 = undefined;
        for (v.tiles.values()) |id| {
            var w: Writer = .fixed(&buffer);
            kitty.delete(&w, id) catch unreachable;
            v.terminal.write(w.buffered()) catch {};
        }
        v.tiles.clearAndFree(v.ctx.gpa);
    }
};
