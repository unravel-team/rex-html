// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");
const cli = @import("cli.zig");
const render = @import("render.zig");
const rex = @import("rex.zig");
const view = @import("view.zig");
const version = @import("build_options").version;

const Io = std.Io;
const Allocator = std.mem.Allocator;

/// Exit status: 0 for success, 1 for a failure at run time, 2 for a bad
/// command line.
const Failure = error{Failed};

/// What each command needs from the process.
pub const Context = struct {
    /// Lives until the process ends. Nothing is freed one by one.
    a: Allocator,
    /// For memory that a long-running command frees.
    gpa: Allocator,
    io: Io,
    env: *const std.process.Environ.Map,
    out: *Io.Writer,
    err: *Io.Writer,

    /// Report a failure in one line on stderr.
    pub fn fail(ctx: *const Context, comptime format: []const u8, args: anytype) Failure {
        ctx.err.print("rex-html: " ++ format ++ "\n", args) catch {};
        return error.Failed;
    }

    /// Print a value as one line of JSON. Field order is the order of the
    /// struct fields.
    pub fn json(ctx: *const Context, value: anytype) !void {
        try std.json.Stringify.value(value, .{}, ctx.out);
        try ctx.out.writeByte('\n');
    }

    /// The absolute path of a file that exists.
    pub fn resolve(ctx: *const Context, file: []const u8) ![:0]u8 {
        return Io.Dir.cwd().realPathFileAlloc(ctx.io, file, ctx.a) catch |err|
            return ctx.fail("cannot read {s}: {s}", .{ file, @errorName(err) });
    }

    /// Open a page, or explain why WebKit refused.
    pub fn load(ctx: *const Context, path: [:0]const u8, width: u32) !render.Page {
        var page = render.Page.open(width, render.default_view_height) catch return ctx.fail("cannot start WebKit", .{});
        errdefer page.close();
        page.load(path) catch return ctx.fail("cannot load {s}: {s}", .{ path, page.message() });
        return page;
    }
};

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    var out_buffer: [4096]u8 = undefined;
    var err_buffer: [1024]u8 = undefined;
    var stdout = Io.File.Writer.initStreaming(.stdout(), init.io, &out_buffer);
    var stderr = Io.File.Writer.initStreaming(.stderr(), init.io, &err_buffer);
    const ctx: Context = .{ .a = a, .gpa = init.gpa, .io = init.io, .env = init.environ_map, .out = &stdout.interface, .err = &stderr.interface };

    var problem: cli.Problem = .{};
    const command = cli.parse(args[1..], &problem) catch {
        try ctx.err.print("{s}\n{s}", .{ problem.message, problem.topic.usage() });
        try ctx.err.flush();
        std.process.exit(2);
    };
    const status: u8 = if (run(&ctx, command)) 0 else |err| switch (err) {
        error.Failed => 1,
        else => blk: {
            ctx.err.print("rex-html: {s}\n", .{@errorName(err)}) catch {};
            break :blk 1;
        },
    };
    ctx.out.flush() catch {};
    ctx.err.flush() catch {};
    std.process.exit(status);
}

fn run(ctx: *const Context, command: cli.Command) !void {
    switch (command) {
        .help => |topic| try ctx.out.writeAll(topic.usage()),
        .version => try ctx.out.writeAll(version ++ "\n"),
        .view => |file| try view.run(ctx, file),
        .open => |file| try rex.open(ctx, file),
        .setup => |json| try rex.setup(ctx, json),
        .status => |json| try rex.status(ctx, json),
        .remove => |json| try rex.remove(ctx, json),
        .skill_show => try ctx.out.writeAll(@embedFile("assets/SKILL.md")),
        .render => |options| try renderPng(ctx, options),
        .text => |options| try printText(ctx, options),
    }
}

fn renderPng(ctx: *const Context, options: cli.Render) !void {
    const path = try ctx.resolve(options.file);
    var page = try ctx.load(path, options.width);
    defer page.close();
    page.settle() catch return ctx.fail("cannot draw {s}: {s}", .{ path, page.message() });
    page.fit() catch return ctx.fail("cannot draw {s}: {s}", .{ path, page.message() });
    const png = page.snapshot(ctx.a, 0, page.height) catch return ctx.fail("cannot draw {s}: {s}", .{ path, page.message() });
    Io.Dir.cwd().writeFile(ctx.io, .{ .sub_path = options.out, .data = png }) catch |err|
        return ctx.fail("cannot write {s}: {s}", .{ options.out, @errorName(err) });
    if (options.json) {
        try ctx.json(.{ .status = "ok", .out = options.out, .width = page.width, .height = page.height });
    } else {
        try ctx.out.print("Wrote {s} ({d} x {d} pixels)\n", .{ options.out, page.width, page.height });
    }
}

fn printText(ctx: *const Context, options: cli.Text) !void {
    const path = try ctx.resolve(options.file);
    var page = try ctx.load(path, cli.default_width);
    defer page.close();
    page.settle() catch return ctx.fail("cannot read {s}: {s}", .{ path, page.message() });
    const Result = struct { title: []const u8, text: []const u8 };
    const result = page.eval(Result, ctx.a, "return __rexhtml.text()", null) catch
        return ctx.fail("cannot read {s}: {s}", .{ path, page.message() });
    if (options.json) {
        try ctx.json(.{ .status = "ok", .title = result.title, .text = result.text });
    } else {
        try ctx.out.writeAll(result.text);
        if (!std.mem.endsWith(u8, result.text, "\n")) try ctx.out.writeByte('\n');
    }
}

test {
    _ = cli;
    _ = render;
    _ = rex;
    _ = view;
    _ = @import("input.zig");
    _ = @import("kitty.zig");
}
