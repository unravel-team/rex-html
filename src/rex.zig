// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
//
// The Rex side of rex-html: `open` makes a split that runs the viewer, and
// `setup`, `status` and `remove` manage one action in the Rex configuration.
const std = @import("std");
const view = @import("view.zig");
const Context = @import("main.zig").Context;

const Dir = std.Io.Dir;

/// The file that adds the action. Its first line marks it as ours.
pub const action_file = @embedFile("assets/rex_html.lua");
const owner_mark = "-- Installed by rex-html setup.";
/// The line that loads the file. Its comment marks it as ours.
const init_mark = "-- added by rex-html setup";
const init_line = "require(\"rex_html\")  " ++ init_mark;

comptime {
    std.debug.assert(std.mem.startsWith(u8, action_file, owner_mark));
}

/// In a Rex pane, show the page in a new split beside that pane. In any
/// other terminal, show it here.
pub fn open(ctx: *const Context, file: []const u8) !void {
    const block = ctx.env.get("REX_BLOCK") orelse return view.run(ctx, file);
    const path = try ctx.resolve(file);
    const self = std.process.executablePathAlloc(ctx.io, ctx.a) catch return ctx.fail("cannot find the rex-html executable", .{});
    // `--shell=none` starts the viewer with no shell between, so the path
    // needs no quoting.
    const done = try run(ctx, &.{ "rex", "split", "--block", block, "--shell=none", "--", self, "view", path });
    if (!done.ok) return ctx.fail("rex split failed: {s}", .{firstLine(done.output)});
    try ctx.out.print("Opened {s} in a split\n", .{path});
}

/// Where Rex keeps its configuration. Rex reads REX_CONFIG first, then
/// XDG_CONFIG_HOME, then ~/.config.
const Paths = struct {
    directory: []const u8,
    init: []const u8,
    action: []const u8,

    fn find(ctx: *const Context) !Paths {
        const a = ctx.a;
        var init: []const u8 = undefined;
        if (nonEmpty(ctx.env.get("REX_CONFIG"))) |file| {
            init = file;
        } else if (nonEmpty(ctx.env.get("XDG_CONFIG_HOME"))) |config| {
            init = try std.fs.path.join(a, &.{ config, "rex", "init.lua" });
        } else if (nonEmpty(ctx.env.get("HOME"))) |home| {
            init = try std.fs.path.join(a, &.{ home, ".config", "rex", "init.lua" });
        } else return ctx.fail("cannot find the Rex configuration: HOME is not set", .{});
        const directory = std.fs.path.dirname(init) orelse ".";
        return .{ .directory = directory, .init = init, .action = try std.fs.path.join(a, &.{ directory, "rex_html.lua" }) };
    }
};

fn nonEmpty(value: ?[]const u8) ?[]const u8 {
    const text = value orelse return null;
    return if (text.len == 0) null else text;
}

/// What is on disk for one of the two files.
const Found = union(enum) {
    missing,
    /// A link, or something that is not a plain file. Another tool
    /// manages it, so rex-html does not write to it.
    foreign,
    text: []const u8,

    fn read(ctx: *const Context, path: []const u8) !Found {
        const stat = Dir.cwd().statFile(ctx.io, path, .{ .follow_symlinks = false }) catch |err| switch (err) {
            error.FileNotFound => return .missing,
            else => return ctx.fail("cannot read {s}: {s}", .{ path, @errorName(err) }),
        };
        if (stat.kind != .file) return .foreign;
        const text = Dir.cwd().readFileAlloc(ctx.io, path, ctx.a, .limited(4 << 20)) catch |err|
            return ctx.fail("cannot read {s}: {s}", .{ path, @errorName(err) });
        return .{ .text = text };
    }

    /// Put the file back as it was.
    fn restore(found: Found, ctx: *const Context, path: []const u8) void {
        switch (found) {
            .missing => Dir.cwd().deleteFile(ctx.io, path) catch {},
            .text => |text| Dir.cwd().writeFile(ctx.io, .{ .sub_path = path, .data = text }) catch {},
            .foreign => {},
        }
    }
};

const ActionState = enum { current, outdated, missing, foreign };

fn actionState(found: Found) ActionState {
    return switch (found) {
        .missing => .missing,
        .foreign => .foreign,
        .text => |text| if (std.mem.eql(u8, text, action_file)) .current else if (std.mem.startsWith(u8, text, owner_mark)) .outdated else .foreign,
    };
}

fn hasInitLine(found: Found) bool {
    return switch (found) {
        .text => |text| std.mem.indexOf(u8, text, init_mark) != null,
        else => false,
    };
}

pub fn setup(ctx: *const Context, json: bool) !void {
    const paths = try Paths.find(ctx);
    const old_init = try Found.read(ctx, paths.init);
    const old_action = try Found.read(ctx, paths.action);
    if (old_init == .foreign) {
        return ctx.fail("{s} is a link or not a plain file, so setup does not change it. Add this line to it: {s}", .{ paths.init, init_line });
    }
    if (actionState(old_action) == .foreign) {
        return ctx.fail("{s} exists and rex-html did not write it. Move it away, then run setup again.", .{paths.action});
    }
    // Do not add to a configuration that is already broken: a later error
    // would then look like ours.
    if (old_init == .text) {
        const before = try check(ctx, paths.init);
        if (!before.ok) return ctx.fail("rex config check reports errors in {s}. Correct them, then run setup again. Nothing changed.\n{s}", .{ paths.init, before.output });
    }

    Dir.cwd().createDirPath(ctx.io, paths.directory) catch |err|
        return ctx.fail("cannot create {s}: {s}", .{ paths.directory, @errorName(err) });
    Dir.cwd().writeFile(ctx.io, .{ .sub_path = paths.action, .data = action_file }) catch |err|
        return ctx.fail("cannot write {s}: {s}", .{ paths.action, @errorName(err) });
    const wrote_init = !hasInitLine(old_init);
    if (wrote_init) {
        const old = if (old_init == .text) old_init.text else "";
        const gap = if (old.len == 0 or std.mem.endsWith(u8, old, "\n")) "" else "\n";
        const new = try std.mem.concat(ctx.a, u8, &.{ old, gap, init_line, "\n" });
        Dir.cwd().writeFile(ctx.io, .{ .sub_path = paths.init, .data = new }) catch |err| {
            old_action.restore(ctx, paths.action);
            return ctx.fail("cannot write {s}: {s}", .{ paths.init, @errorName(err) });
        };
    }
    const after = try check(ctx, paths.init);
    if (!after.ok) {
        old_init.restore(ctx, paths.init);
        old_action.restore(ctx, paths.action);
        return ctx.fail("rex config check reports errors with the new action. Both files are back as they were.\n{s}", .{after.output});
    }
    if (json) {
        try ctx.json(.{ .status = "installed", .directory = paths.directory, .action = "html_open", .changed_init = wrote_init });
    } else {
        try ctx.out.print("Wrote {s}\n", .{paths.action});
        if (wrote_init) try ctx.out.print("Added one line to {s}\n", .{paths.init});
        try ctx.out.writeAll(
            \\Rex now has the action "HTML: Open beside this pane" (html_open).
            \\To load it in a running Rex server, run: rex config reload
            \\
        );
    }
}

pub fn status(ctx: *const Context, json: bool) !void {
    const paths = try Paths.find(ctx);
    const init = try Found.read(ctx, paths.init);
    const action = actionState(try Found.read(ctx, paths.action));
    const line = hasInitLine(init);
    const state = if (action == .current and line) "installed" else if (action == .missing and !line) "not_installed" else "incomplete";
    if (json) {
        try ctx.json(.{ .status = state, .directory = paths.directory, .action_file = @tagName(action), .init_line = line });
        return;
    }
    try ctx.out.print("Rex configuration: {s}\n", .{paths.directory});
    try ctx.out.print("rex_html.lua: {s}\n", .{switch (action) {
        .current => "current",
        .outdated => "from another version of rex-html",
        .missing => "not installed",
        .foreign => "not written by rex-html",
    }});
    try ctx.out.print("init.lua line: {s}\n", .{if (line) "present" else "not present"});
    try ctx.out.writeAll(if (action == .current and line)
        "The action html_open is installed.\n"
    else if (action == .missing and !line)
        "The action html_open is not installed. To install it, run: rex-html setup\n"
    else
        "The installation is not complete. To repair it, run: rex-html setup\n");
}

pub fn remove(ctx: *const Context, json: bool) !void {
    const paths = try Paths.find(ctx);
    const init = try Found.read(ctx, paths.init);
    const action = try Found.read(ctx, paths.action);
    const had_line = hasInitLine(init);
    if (had_line) {
        // Keep every line but ours, with the line ends as they were.
        var kept: std.ArrayList(u8) = .empty;
        var lines = std.mem.splitScalar(u8, init.text, '\n');
        while (lines.next()) |line| {
            if (std.mem.indexOf(u8, line, init_mark) != null) continue;
            try kept.appendSlice(ctx.a, line);
            if (lines.peek() != null) try kept.append(ctx.a, '\n');
        }
        Dir.cwd().writeFile(ctx.io, .{ .sub_path = paths.init, .data = kept.items }) catch |err|
            return ctx.fail("cannot write {s}: {s}", .{ paths.init, @errorName(err) });
    }
    const owned = switch (actionState(action)) {
        .current, .outdated => true,
        .missing, .foreign => false,
    };
    if (owned) Dir.cwd().deleteFile(ctx.io, paths.action) catch |err|
        return ctx.fail("cannot remove {s}: {s}", .{ paths.action, @errorName(err) });
    if (json) {
        try ctx.json(.{ .status = "removed", .directory = paths.directory, .removed_file = owned, .changed_init = had_line });
        return;
    }
    if (owned) try ctx.out.print("Removed {s}\n", .{paths.action});
    if (had_line) try ctx.out.print("Removed one line from {s}\n", .{paths.init});
    if (!owned and !had_line) {
        try ctx.out.writeAll("Nothing to remove.\n");
    } else {
        try ctx.out.writeAll("To drop the action from a running Rex server, run: rex config reload\n");
    }
}

const Result = struct { ok: bool, output: []const u8 };

/// Load the configuration file with `rex config check`. This reads the
/// file only. It starts no server and changes nothing.
fn check(ctx: *const Context, init: []const u8) !Result {
    return run(ctx, &.{ "rex", "--autostart=false", "config", "check", init });
}

fn run(ctx: *const Context, argv: []const []const u8) !Result {
    const result = std.process.run(ctx.a, ctx.io, .{ .argv = argv }) catch |err| switch (err) {
        error.FileNotFound => return ctx.fail("rex is not on PATH. Install Rex, or add its command-line tool to PATH.", .{}),
        else => return ctx.fail("cannot run {s}: {s}", .{ argv[0], @errorName(err) }),
    };
    const output = std.mem.trim(u8, if (result.stderr.len != 0) result.stderr else result.stdout, " \r\n");
    return .{ .ok = result.term.success(), .output = output };
}

fn firstLine(text: []const u8) []const u8 {
    return text[0 .. std.mem.indexOfScalar(u8, text, '\n') orelse text.len];
}
