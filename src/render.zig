// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
//
// A web page in an off-screen WebKit view. This file is the Zig side of
// render.m. All sizes are in pixels.
const std = @import("std");
const Allocator = std.mem.Allocator;

extern fn rh_open(width: c_int, height: c_int, script: ?[*:0]const u8) ?*anyopaque;
extern fn rh_close(view: *anyopaque) void;
extern fn rh_error(view: *anyopaque) [*:0]const u8;
extern fn rh_load(view: *anyopaque, path: [*:0]const u8, timeout_seconds: f64) c_int;
extern fn rh_resize(view: *anyopaque, width: c_int, height: c_int) void;
extern fn rh_zoom(view: *anyopaque, zoom: f64) void;
extern fn rh_eval(view: *anyopaque, body: [*:0]const u8, args_json: ?[*:0]const u8) ?[*:0]u8;
extern fn rh_snapshot(view: *anyopaque, y: c_int, height: c_int, png: *?[*]u8, len: *usize) c_int;
extern fn rh_png_decode(png: [*]const u8, len: usize, rgba: *?[*]u8, width: *c_int, height: *c_int) c_int;
extern fn rh_pump(seconds: f64) void;
extern fn rh_free(pointer: ?*anyopaque) void;

const page_script = @embedFile("page.js");
const load_seconds = 20.0;

/// The view height for `render` and `text`, which have no pane.
pub const default_view_height = 800;

pub const Error = error{ WebKit, OutOfMemory };

pub const Page = struct {
    view: *anyopaque,
    width: u32,
    /// The height that the page sees as its window, before the view grows.
    view_height: u32,
    zoom: f64 = 1,
    /// The page height at the current width and zoom. A page is never
    /// shorter than its window, as in a browser.
    height: u32 = 0,

    pub fn open(width: u32, view_height: u32) Error!Page {
        const view = rh_open(@intCast(width), @intCast(view_height), page_script) orelse return error.WebKit;
        return .{ .view = view, .width = width, .view_height = view_height };
    }

    pub fn close(page: *Page) void {
        rh_close(page.view);
    }

    /// The reason for the last `error.WebKit`.
    pub fn message(page: *const Page) []const u8 {
        return std.mem.span(rh_error(page.view));
    }

    /// Load a file and measure the page.
    pub fn load(page: *Page, path: [:0]const u8) Error!void {
        if (rh_load(page.view, path, load_seconds) != 0) return error.WebKit;
        try page.layout(page.width, page.view_height, page.zoom);
    }

    /// Set the window size and zoom, then make the view as tall as the
    /// page, so that each part of the page can be drawn without scrolling.
    pub fn layout(page: *Page, width: u32, view_height: u32, zoom: f64) Error!void {
        page.width = width;
        page.view_height = view_height;
        page.zoom = zoom;
        rh_zoom(page.view, zoom);
        rh_resize(page.view, @intCast(width), @intCast(view_height));
        var height = try page.measure();
        // A page that sizes itself from the view height can change when
        // the view grows. Measure one more time and stop.
        rh_resize(page.view, @intCast(width), @intCast(height));
        height = try page.measure();
        rh_resize(page.view, @intCast(width), @intCast(height));
        page.height = height;
    }

    /// Cut the empty space below a page that is shorter than its window.
    /// A page reports its window height at least, so measure it in a
    /// window of one pixel to find where the content ends.
    pub fn fit(page: *Page) Error!void {
        if (page.height > page.view_height) return;
        rh_resize(page.view, @intCast(page.width), 1);
        page.height = @min(try page.measure(), page.view_height);
        rh_resize(page.view, @intCast(page.width), @intCast(page.height));
    }

    fn measure(page: *Page) Error!u32 {
        var buffer: [64]u8 = undefined;
        var fixed: std.heap.FixedBufferAllocator = .init(&buffer);
        const css_height = try page.eval(f64, fixed.allocator(), "return __rexhtml.height()", null);
        return @max(1, toPixels(css_height, page.zoom));
    }

    /// Give the page time to finish drawing itself with its own scripts.
    /// Returns when the page stops changing, or after about five seconds.
    pub fn settle(page: *Page) Error!void {
        var last: i64 = -1;
        for (0..33) |_| {
            rh_pump(0.15);
            const now = try page.changes();
            if (now == last) break;
            last = now;
        }
        try page.layout(page.width, page.view_height, page.zoom);
    }

    /// A counter that grows each time the page changes itself.
    pub fn changes(page: *Page) Error!i64 {
        var buffer: [64]u8 = undefined;
        var fixed: std.heap.FixedBufferAllocator = .init(&buffer);
        return page.eval(i64, fixed.allocator(), "return __rexhtml.changes", null);
    }

    /// Run a JavaScript function body in the page and parse what it
    /// returns. `args` is a JSON object whose keys become variables.
    pub fn eval(page: *Page, comptime T: type, a: Allocator, body: [:0]const u8, args: ?[:0]const u8) Error!T {
        const raw = rh_eval(page.view, body, if (args) |text| text.ptr else null) orelse return error.WebKit;
        defer rh_free(raw);
        return std.json.parseFromSliceLeaky(T, a, std.mem.span(raw), .{ .ignore_unknown_fields = true, .allocate = .alloc_always }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.WebKit,
        };
    }

    /// Run a JavaScript function body in the page and drop what it returns.
    pub fn run(page: *Page, body: [:0]const u8) Error!void {
        rh_free(rh_eval(page.view, body, null) orelse return error.WebKit);
    }

    /// A PNG of the rows y .. y+height at the full page width.
    pub fn snapshot(page: *Page, a: Allocator, y: u32, height: u32) Error![]u8 {
        var png: ?[*]u8 = null;
        var len: usize = 0;
        if (rh_snapshot(page.view, @intCast(y), @intCast(height), &png, &len) != 0) return error.WebKit;
        defer rh_free(png);
        return a.dupe(u8, png.?[0..len]);
    }
};

/// CSS pixels to view pixels.
pub fn toPixels(css: f64, zoom: f64) u32 {
    return @intFromFloat(@ceil(@max(0, css) * zoom));
}

/// Let WebKit do pending work for a moment.
pub fn pump(seconds: f64) void {
    rh_pump(seconds);
}

pub const Bitmap = struct {
    rgba: []u8,
    width: u32,
    height: u32,

    pub fn pixel(bitmap: Bitmap, x: u32, y: u32) [3]u8 {
        const at = (@as(usize, y) * bitmap.width + x) * 4;
        return bitmap.rgba[at..][0..3].*;
    }
};

pub fn decodePng(a: Allocator, png: []const u8) Error!Bitmap {
    var rgba: ?[*]u8 = null;
    var width: c_int = 0;
    var height: c_int = 0;
    if (rh_png_decode(png.ptr, png.len, &rgba, &width, &height) != 0) return error.WebKit;
    defer rh_free(rgba);
    const w: u32 = @intCast(width);
    const h: u32 = @intCast(height);
    return .{ .rgba = try a.dupe(u8, rgba.?[0 .. @as(usize, w) * h * 4]), .width = w, .height = h };
}

const fixture = "tests/fixtures/table.html";

fn openFixture(a: Allocator, io: std.Io, width: u32) !Page {
    const path = try std.Io.Dir.cwd().realPathFileAlloc(io, fixture, a);
    defer a.free(path);
    var page = try Page.open(width, default_view_height);
    errdefer page.close();
    try page.load(path);
    return page;
}

test "a snapshot holds the fixture colors at their places" {
    const a = std.testing.allocator;
    var page = try openFixture(a, std.testing.io, 1000);
    defer page.close();
    try std.testing.expectEqual(3000, page.height);
    const png = try page.snapshot(a, 0, page.height);
    defer a.free(png);
    const bitmap = try decodePng(a, png);
    defer a.free(bitmap.rgba);
    try std.testing.expectEqual(1000, bitmap.width);
    try std.testing.expectEqual(3000, bitmap.height);
    try std.testing.expectEqual([3]u8{ 255, 0, 0 }, bitmap.pixel(100, 50));
    try std.testing.expectEqual([3]u8{ 0, 0, 255 }, bitmap.pixel(900, 50));
    try std.testing.expectEqual([3]u8{ 255, 255, 255 }, bitmap.pixel(500, 50));
    try std.testing.expectEqual([3]u8{ 0, 128, 0 }, bitmap.pixel(500, 2499));
    try std.testing.expectEqual([3]u8{ 255, 255, 255 }, bitmap.pixel(500, 2501));
}

test "a part of the page starts at the row that the caller names" {
    const a = std.testing.allocator;
    var page = try openFixture(a, std.testing.io, 600);
    defer page.close();
    const png = try page.snapshot(a, 2390, 20);
    defer a.free(png);
    const bitmap = try decodePng(a, png);
    defer a.free(bitmap.rgba);
    try std.testing.expectEqual(600, bitmap.width);
    try std.testing.expectEqual(20, bitmap.height);
    try std.testing.expectEqual([3]u8{ 255, 255, 255 }, bitmap.pixel(300, 9));
    try std.testing.expectEqual([3]u8{ 0, 128, 0 }, bitmap.pixel(300, 10));
}

test "zoom makes the page taller and its boxes larger" {
    const a = std.testing.allocator;
    var page = try openFixture(a, std.testing.io, 1000);
    defer page.close();
    try page.layout(1000, default_view_height, 2);
    try std.testing.expectEqual(6000, page.height);
    const png = try page.snapshot(a, 0, 400);
    defer a.free(png);
    const bitmap = try decodePng(a, png);
    defer a.free(bitmap.rgba);
    try std.testing.expectEqual([3]u8{ 255, 0, 0 }, bitmap.pixel(390, 190));
    try std.testing.expectEqual([3]u8{ 255, 255, 255 }, bitmap.pixel(410, 190));
}

test "the page script reads text, links and matches" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var page = try openFixture(a, std.testing.io, 1000);
    defer page.close();

    const Text = struct { title: []const u8, text: []const u8 };
    const text = try page.eval(Text, a, "return __rexhtml.text()", null);
    try std.testing.expectEqualStrings("Quarterly report", text.title);
    for ([_][]const u8{ "Quarterly report", "Region", "Units", "North", "120", "South", "80", "Totals" }) |word| {
        try std.testing.expect(std.mem.indexOf(u8, text.text, word) != null);
    }

    const Click = struct { kind: []const u8, y: f64 = 0 };
    const link = try page.eval(Click, a, "return __rexhtml.click(x, y)", "{\"x\":50,\"y\":220}");
    try std.testing.expectEqualStrings("anchor", link.kind);
    try std.testing.expectEqual(2400, link.y);
    const blank = try page.eval(Click, a, "return __rexhtml.click(x, y)", "{\"x\":500,\"y\":1500}");
    try std.testing.expectEqualStrings("none", blank.kind);

    const heading = try page.snapshot(a, 2400, 100);
    const link_area = try page.snapshot(a, 200, 48);
    const Found = struct { count: u32, index: u32, y: ?f64 };
    const upper = try page.eval(Found, a, "return __rexhtml.find(q, from)", "{\"q\":\"TOTALS\",\"from\":0}");
    try std.testing.expectEqual(2, upper.count);
    try std.testing.expectEqual(0, upper.index);
    try std.testing.expect(upper.y.? >= 200 and upper.y.? < 230);
    // From 300 pixels down, the first match is the heading at 2400. Its
    // text starts a few pixels lower, by an amount that the font decides.
    const lower = try page.eval(Found, a, "return __rexhtml.find(q, from)", "{\"q\":\"totals\",\"from\":300}");
    try std.testing.expectEqual(1, lower.index);
    try std.testing.expect(lower.y.? >= 2400 and lower.y.? < 2430);
    // The marks are part of the next picture, with no wait. The current
    // match and the other match have marks of two colors.
    const heading_current = try page.snapshot(a, 2400, 100);
    try std.testing.expect(!std.mem.eql(u8, heading, heading_current));
    try std.testing.expect(!std.mem.eql(u8, link_area, try page.snapshot(a, 200, 48)));
    const first = try page.eval(f64, a, "return __rexhtml.show(0)", null);
    try std.testing.expect(first >= 200 and first < 230);
    const heading_other = try page.snapshot(a, 2400, 100);
    try std.testing.expect(!std.mem.eql(u8, heading, heading_other));
    try std.testing.expect(!std.mem.eql(u8, heading_current, heading_other));
    // "North" and "120" are in two table cells. A match can cross them.
    try std.testing.expectEqual(1, (try page.eval(Found, a, "return __rexhtml.find(q, from)", "{\"q\":\"north120\",\"from\":0}")).count);
    // A text that is absent removes the marks. Marks are not page changes.
    const absent = try page.eval(Found, a, "return __rexhtml.find(q, from)", "{\"q\":\"absent\",\"from\":0}");
    try std.testing.expectEqual(0, absent.count);
    try std.testing.expectEqual(null, absent.y);
    try std.testing.expectEqualSlices(u8, heading, try page.snapshot(a, 2400, 100));
    try std.testing.expectEqualSlices(u8, link_area, try page.snapshot(a, 200, 48));
    pump(0.05);
    try std.testing.expectEqual(0, try page.changes());
}

test "a short page fills its window, and fit cuts it to its content" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "short.html", .data = "<!doctype html><body style='margin:0'><div style='height:120px;background:#ff0000'></div>" });
    const path = try tmp.dir.realPathFileAlloc(std.testing.io, "short.html", a);
    defer a.free(path);
    var page = try Page.open(400, 600);
    defer page.close();
    try page.load(path);
    try std.testing.expectEqual(600, page.height);
    try page.fit();
    try std.testing.expectEqual(120, page.height);
    const png = try page.snapshot(a, 0, page.height);
    defer a.free(png);
    const bitmap = try decodePng(a, png);
    defer a.free(bitmap.rgba);
    try std.testing.expectEqual(120, bitmap.height);
    try std.testing.expectEqual([3]u8{ 255, 0, 0 }, bitmap.pixel(200, 119));
}
