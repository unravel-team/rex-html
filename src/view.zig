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
/// One press of + or - changes the zoom by this factor.
const zoom_step = 1.25;
const min_zoom = 0.25;
const max_zoom = 4.0;
/// Rows of the page that stay above a match that the viewer scrolls to.
const match_margin = 3;
/// How often the viewer looks for a changed file or a changed page.
const watch_ms = 300;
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
    viewer.page = render.Page.open(viewer.columns * viewer.cell_width, viewer.rows * viewer.cell_height) catch {
        terminal.leave();
        return ctx.fail("cannot start WebKit", .{});
    };
    defer viewer.page.close();
    // The alternate screen keeps the shell text. Mouse mode 1000 reports
    // clicks and the wheel. Mode 1006 allows large coordinates. Mode 1016
    // reports positions in pixels, for terminals that have it.
    terminal.write("\x1b[?1049h\x1b[?25l\x1b[?1000h\x1b[?1006h") catch {};
    if (viewer.pixel_mouse) terminal.write("\x1b[?1016h") catch {};
    defer {
        viewer.dropTiles();
        terminal.write("\x1b[?1016l\x1b[?1006l\x1b[?1000l\x1b[?25h\x1b[?1049l") catch {};
        terminal.leave();
    }
    viewer.page.load(path) catch return ctx.fail("cannot load {s}: {s}", .{ path, viewer.page.message() });
    viewer.stamp = viewer.readStamp();
    viewer.loop() catch |err| switch (err) {
        error.WebKit => return ctx.fail("cannot draw {s}: {s}", .{ path, viewer.page.message() }),
        // The pane closed. There is no one to tell.
        error.Closed => {},
        else => return err,
    };
}

const Action = enum { none, redraw, quit };

fn isHtml(path: []const u8) bool {
    for ([_][]const u8{ ".html", ".htm", ".xhtml" }) |ending| {
        if (std.ascii.endsWithIgnoreCase(path, ending)) return true;
    }
    return false;
}

test isHtml {
    try std.testing.expect(isHtml("/a/b.html"));
    try std.testing.expect(isHtml("/a/B.HTM"));
    try std.testing.expect(isHtml("page.xhtml"));
    try std.testing.expect(!isHtml("/a/paper.pdf"));
    try std.testing.expect(!isHtml("/a/html"));
}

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
    /// True when mouse reports give pixels. False when they give cells.
    pixel_mouse: bool = false,

    /// The page height in cell rows, and the page row at the top of the pane.
    total_rows: u32 = 0,
    top: u32 = 0,

    /// Tile number to the image ID that the terminal holds for it.
    tiles: std.AutoArrayHashMapUnmanaged(u32, u24) = .empty,
    next_id: u24 = 1,

    /// The state of the file and of the page when they were last drawn.
    stamp: ?Stamp = null,
    page_changes: i64 = 0,
    watched_at: i64 = 0,
    /// A short message on the status line. The next key clears it.
    note: []const u8 = "",

    /// The zoom that the user chose with + and -.
    user_zoom: f64 = 1,

    /// The text to find, the number of matches, and the current match.
    query: Text = .{},
    matches: u32 = 0,
    match: u32 = 0,
    /// After `/`, keys go to this text until Enter or Escape.
    typing: bool = false,
    entry: Text = .{},

    /// A short text that the user types.
    const Text = struct {
        bytes: [96]u8 = undefined,
        len: usize = 0,

        fn slice(text: *const Text) []const u8 {
            return text.bytes[0..text.len];
        }

        fn append(text: *Text, char: u21) void {
            var encoded: [4]u8 = undefined;
            const count = std.unicode.utf8Encode(char, &encoded) catch return;
            if (text.len + count > text.bytes.len) return;
            @memcpy(text.bytes[text.len..][0..count], encoded[0..count]);
            text.len += count;
        }

        /// Remove the last character, which can be several bytes long.
        fn removeLast(text: *Text) void {
            while (text.len > 0) {
                text.len -= 1;
                if (text.bytes[text.len] & 0xc0 != 0x80) break;
            }
        }
    };

    /// What tells one version of a file from the next.
    const Stamp = struct {
        inode: std.Io.File.INode,
        size: u64,
        mtime: i96,
    };

    /// Ask the terminal what it can do. False when it has no Kitty graphics.
    fn probe(v: *Viewer) bool {
        // Each terminal answers the last query, so the wait ends early.
        v.terminal.write(kitty.query ++ "\x1b[16t\x1b[?1016$p\x1b[c") catch return false;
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
                .mode => |mode| if (mode.number == 1016) {
                    v.pixel_mouse = mode.known;
                },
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
            if (try v.watch()) redraw = true;
            if (redraw) {
                try v.paint();
            } else if (bytes.len == 0) try v.prefetch();
        }
    }

    fn readStamp(v: *const Viewer) ?Stamp {
        const stat = std.Io.Dir.cwd().statFile(v.ctx.io, v.path, .{}) catch return null;
        return .{ .inode = stat.inode, .size = stat.size, .mtime = stat.mtime.nanoseconds };
    }

    /// Look for a new version of the file, and for changes that the page
    /// made to itself. True when the pane must be drawn again.
    fn watch(v: *Viewer) !bool {
        const now: i64 = @intCast(@divFloor(std.Io.Timestamp.now(v.ctx.io, .awake).nanoseconds, std.time.ns_per_ms));
        if (now - v.watched_at < watch_ms) return false;
        v.watched_at = now;
        // A program that saves a file can remove it for a moment. Keep the
        // page until the file is back.
        if (v.readStamp()) |stamp| {
            if (v.stamp == null or !std.meta.eql(stamp, v.stamp.?)) {
                v.stamp = stamp;
                try v.reload();
                v.note = "reloaded";
                return true;
            }
        }
        if (try v.page.changes() == v.page_changes) return false;
        try v.layout();
        return true;
    }

    /// Load the file again. The scroll position stays.
    fn reload(v: *Viewer) !void {
        v.page.load(v.path) catch |err| switch (err) {
            error.WebKit => {
                v.note = "cannot load the file";
                return;
            },
            else => return err,
        };
        try v.layout();
        if (v.query.len != 0) try v.find(false);
    }

    fn handle(v: *Viewer, event: input.Event) !Action {
        if (v.note.len != 0 and (event == .char or event == .key)) {
            v.note = "";
            return if (try v.act(event) == .quit) .quit else .redraw;
        }
        return v.act(event);
    }

    fn act(v: *Viewer, event: input.Event) !Action {
        if (v.typing) return v.typeQuery(event);
        switch (event) {
            .char => |char| switch (char) {
                'q' => return .quit,
                '+', '=' => return v.setZoom(v.user_zoom * zoom_step),
                '-' => return v.setZoom(v.user_zoom / zoom_step),
                '0' => return v.setZoom(1),
                '/' => {
                    v.typing = true;
                    v.entry.len = 0;
                    return .redraw;
                },
                'o' => {
                    v.openOutside(v.path);
                    return .redraw;
                },
                'n' => return v.nextMatch(1),
                'N' => return v.nextMatch(-1),
                'r' => {
                    try v.reload();
                    v.note = "reloaded";
                    return .redraw;
                },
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
                .escape => if (v.query.len != 0) {
                    v.query.len = 0;
                    try v.find(false);
                    return .redraw;
                },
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
                .press => return v.click(mouse.x, mouse.y),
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

    /// A click on the page. A link in the page scrolls to its target. A
    /// link to a local HTML file loads that file. Any other link opens
    /// outside the pane.
    fn click(v: *Viewer, x: u32, y: u32) !Action {
        // A report in cells names the cell. Use the middle of that cell.
        const pane_x = if (v.pixel_mouse) x else (x -| 1) * v.cell_width + v.cell_width / 2;
        const pane_y = if (v.pixel_mouse) y else (y -| 1) * v.cell_height + v.cell_height / 2;
        if (pane_x >= v.columns * v.cell_width or pane_y >= v.rows * v.cell_height) return .none;
        var arena: std.heap.ArenaAllocator = .init(v.ctx.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const args = try std.json.Stringify.valueAlloc(a, .{
            .x = @as(f64, @floatFromInt(pane_x)) / v.page.zoom,
            .y = @as(f64, @floatFromInt(v.top * v.cell_height + pane_y)) / v.page.zoom,
        }, .{});
        const Hit = struct { kind: []const u8, y: f64 = 0, path: []const u8 = "", fragment: []const u8 = "", url: []const u8 = "" };
        const hit = try v.page.eval(Hit, a, "return __rexhtml.click(x, y)", try a.dupeSentinel(u8, args, 0));
        if (std.mem.eql(u8, hit.kind, "anchor")) return v.scrollTo(v.rowOf(hit.y));
        if (std.mem.eql(u8, hit.kind, "url")) {
            v.openOutside(hit.url);
        } else if (std.mem.eql(u8, hit.kind, "file")) {
            if (isHtml(hit.path)) try v.follow(hit.path, hit.fragment) else v.openOutside(hit.path);
        } else return .none;
        return .redraw;
    }

    /// Show another local HTML file in place of this one.
    fn follow(v: *Viewer, path: []const u8, fragment: []const u8) !void {
        std.Io.Dir.cwd().access(v.ctx.io, path, .{}) catch {
            v.note = "the link names a file that is not there";
            return;
        };
        v.path = try v.ctx.a.dupeSentinel(u8, path, 0);
        v.stamp = v.readStamp();
        v.query.len = 0;
        v.matches = 0;
        v.top = 0;
        try v.reload();
        if (fragment.len == 0) return;
        var arena: std.heap.ArenaAllocator = .init(v.ctx.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const args = try std.json.Stringify.valueAlloc(a, .{ .name = fragment }, .{});
        if (try v.page.eval(?f64, a, "return __rexhtml.anchor(name)", try a.dupeSentinel(u8, args, 0))) |css_top| {
            v.top = @min(v.rowOf(css_top), v.maxTop());
        }
    }

    /// Open a file or a link in the default app. In a Rex pane, `rex open`
    /// opens it on the machine of the person who looks at the pane.
    fn openOutside(v: *Viewer, target: []const u8) void {
        const gpa = v.ctx.gpa;
        const in_rex = v.ctx.env.get("REX_BLOCK") != null;
        const argv: []const []const u8 = if (in_rex) &.{ "rex", "open", target } else &.{ "open", target };
        v.note = if (in_rex) "cannot open it: rex open failed" else "cannot open it: open failed";
        const result = std.process.run(gpa, v.ctx.io, .{ .argv = argv }) catch return;
        gpa.free(result.stdout);
        gpa.free(result.stderr);
        if (result.term.success()) v.note = "opened outside the pane";
    }

    /// Keys while the user types the text to find.
    fn typeQuery(v: *Viewer, event: input.Event) !Action {
        switch (event) {
            .char => |char| v.entry.append(char),
            .key => |key| switch (key) {
                .backspace => if (v.entry.len == 0) {
                    v.typing = false;
                } else v.entry.removeLast(),
                .enter => {
                    v.typing = false;
                    v.query = v.entry;
                    try v.find(true);
                },
                .escape, .interrupt => v.typing = false,
                else => return .none,
            },
            else => return .none,
        }
        return .redraw;
    }

    /// Mark every match of the query in the page. With `go`, scroll to the
    /// first match at or below the top of the pane.
    fn find(v: *Viewer, go: bool) !void {
        var arena: std.heap.ArenaAllocator = .init(v.ctx.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const args = try std.json.Stringify.valueAlloc(a, .{ .q = v.query.slice(), .from = v.cssTop() }, .{});
        const Found = struct { count: u32, index: u32, y: ?f64 };
        const found = try v.page.eval(Found, a, "return __rexhtml.find(q, from)", try a.dupeSentinel(u8, args, 0));
        v.matches = found.count;
        v.match = found.index;
        // The marks change the pictures of the page.
        v.dropTiles();
        if (found.count == 0 and v.query.len != 0) v.note = "no match";
        if (go) v.goTo(found.y);
    }

    fn nextMatch(v: *Viewer, step: i64) !Action {
        if (v.matches == 0) return .none;
        v.match = @intCast(@mod(@as(i64, v.match) + step, v.matches));
        var buffer: [64]u8 = undefined;
        var fixed: std.heap.FixedBufferAllocator = .init(&buffer);
        const a = fixed.allocator();
        const args = try std.fmt.allocPrintSentinel(a, "{{\"i\":{d}}}", .{v.match}, 0);
        const css_top = try v.page.eval(?f64, a, "return __rexhtml.show(i)", args);
        v.dropTiles();
        v.goTo(css_top);
        return .redraw;
    }

    /// Put a match near the top of the pane.
    fn goTo(v: *Viewer, css_top: ?f64) void {
        if (css_top) |y| v.top = @min(v.rowOf(y) -| match_margin, v.maxTop());
    }

    /// The page row that holds a CSS pixel position.
    fn rowOf(v: *const Viewer, css_y: f64) u32 {
        return render.toPixels(css_y, v.page.zoom) / v.cell_height;
    }

    /// The top of the pane as a CSS pixel position in the page.
    fn cssTop(v: *const Viewer) f64 {
        return @as(f64, @floatFromInt(v.top * v.cell_height)) / v.page.zoom;
    }

    fn setZoom(v: *Viewer, zoom: f64) !Action {
        const next = std.math.clamp(zoom, min_zoom, max_zoom);
        if (next == v.user_zoom) return .none;
        // Keep the same part of the page at the top of the pane.
        const place = v.cssTop();
        v.user_zoom = next;
        try v.layout();
        v.top = @min(v.rowOf(place), v.maxTop());
        return .redraw;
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
        const zoom = v.user_zoom * @as(f64, @floatFromInt(v.cell_height)) / reference_cell_height;
        try v.page.layout(v.columns * v.cell_width, v.rows * v.cell_height, zoom);
        // The marks of the matches do not move with the text.
        if (v.matches != 0) try v.page.run("__rexhtml.mark()");
        v.page_changes = try v.page.changes();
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
        if (v.typing) {
            line.print(" /{s}\u{2588}", .{v.entry.slice()}) catch {};
        } else {
            line.print(" {s}  ", .{std.fs.path.basename(v.path)}) catch {};
            if (v.maxTop() == 0) {
                line.writeAll("all") catch {};
            } else {
                line.print("{d}%", .{@as(u64, v.top) * 100 / v.maxTop()}) catch {};
            }
            if (v.user_zoom != 1) line.print("  zoom {d:.0}%", .{v.user_zoom * 100}) catch {};
            if (v.matches != 0) line.print("  /{s} {d} of {d}", .{ v.query.slice(), v.match + 1, v.matches }) catch {};
            if (v.note.len != 0) line.print("  {s}", .{v.note}) catch {};
            line.writeAll("  q quit") catch {};
        }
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

    /// While the user does nothing, send the tile below the pane, then the
    /// tile above it, so that the next scroll step has its picture.
    fn prefetch(v: *Viewer) !void {
        if (v.total_rows == 0) return;
        const first = v.top / v.rows;
        const last = @min(v.top + v.rows - 1, v.total_rows - 1) / v.rows;
        const count = (v.total_rows + v.rows - 1) / v.rows;
        const wanted = [_]?u32{ if (last + 1 < count) last + 1 else null, if (first > 0) first - 1 else null };
        for (wanted) |candidate| {
            const number = candidate orelse continue;
            if (v.tiles.contains(number)) continue;
            v.out.clearRetainingCapacity();
            _ = try v.tile(&v.out.writer, number);
            return v.terminal.write(v.out.written());
        }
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
