// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
//
// Command line rules. This file reads arguments and holds the help text.
// It does no input or output.
const std = @import("std");

pub const default_width = 1200;

pub const Topic = enum {
    top,
    view,
    open,
    render,
    text,
    setup,
    status,
    remove,
    skill,

    pub fn usage(topic: Topic) []const u8 {
        return switch (topic) {
            .top =>
            \\Usage: rex-html <command> [options]
            \\
            \\Show HTML files as pictures in a terminal that knows Kitty graphics.
            \\
            \\Commands:
            \\  view FILE               Show the page in this terminal.
            \\  open FILE               In Rex, show the page in a split beside this pane.
            \\  render FILE --out PNG   Write a PNG of the full page.
            \\  text FILE               Print the visible text of the page.
            \\  setup                   Add the action "HTML: Open beside this pane" to Rex.
            \\  status                  Report if the Rex action is installed.
            \\  remove                  Remove the Rex action.
            \\  skill show              Print the guide for agents.
            \\  version                 Print the version.
            \\
            \\Options:
            \\  -h, --help     Show help for rex-html or for one command.
            \\  --version      Print the version.
            \\
            ,
            .view =>
            \\Usage: rex-html view FILE
            \\
            \\Show the page in this terminal. The terminal must know Kitty graphics.
            \\
            \\Keys:
            \\  j, k, arrows   Scroll down and up.
            \\  space, b       Scroll one page down and up.
            \\  g, G           Go to the top and to the bottom.
            \\  +, -, 0        Zoom in, zoom out, and reset the zoom.
            \\  /              Find text. Type the text, then press Enter.
            \\  n, N           Go to the next and to the previous match.
            \\  Escape         Remove the find marks.
            \\  r              Load the file again.
            \\  o              Open the file in the default browser.
            \\  q              Close the viewer.
            \\
            \\The mouse wheel scrolls. A click follows a link: a link in the page
            \\scrolls, a link to a local HTML file loads it, and any other link
            \\opens outside the pane.
            \\The viewer loads the file again when the file changes.
            \\
            \\Options:
            \\  -h, --help     Show this help.
            \\
            ,
            .open =>
            \\Usage: rex-html open FILE
            \\
            \\In a Rex pane, open a split beside the pane and show the page there.
            \\The command returns at once. In any other terminal, open is the same
            \\as view.
            \\
            \\Options:
            \\  -h, --help     Show this help.
            \\
            ,
            .render =>
            \\Usage: rex-html render FILE --out PNG [--width N] [--json]
            \\
            \\Write a PNG of the full page.
            \\
            \\Options:
            \\  --out PNG      The file to write. Required.
            \\  --width N      The page width in pixels. Default: 1200.
            \\  --json         Print one JSON object: status, out, width, height.
            \\  -h, --help     Show this help.
            \\
            ,
            .text =>
            \\Usage: rex-html text FILE [--json]
            \\
            \\Print the visible text of the page.
            \\
            \\Options:
            \\  --json         Print one JSON object: status, title, text.
            \\  -h, --help     Show this help.
            \\
            ,
            .setup =>
            \\Usage: rex-html setup [--json]
            \\
            \\Add the action "HTML: Open beside this pane" (html_open) to Rex.
            \\
            \\setup writes rex_html.lua next to the Rex configuration file and adds
            \\one line to init.lua. Rex reads its configuration from REX_CONFIG, then
            \\from XDG_CONFIG_HOME/rex, then from ~/.config/rex. setup then runs
            \\"rex config check". If the check fails, setup puts both files back.
            \\The action binds no key.
            \\
            \\Options:
            \\  --json         Print one JSON object: status, directory, action, changed_init.
            \\  -h, --help     Show this help.
            \\
            ,
            .status =>
            \\Usage: rex-html status [--json]
            \\
            \\Report if the Rex action is installed. status changes nothing.
            \\
            \\Options:
            \\  --json         Print one JSON object: status, directory, action_file, init_line.
            \\                 status is installed, not_installed or incomplete.
            \\  -h, --help     Show this help.
            \\
            ,
            .remove =>
            \\Usage: rex-html remove [--json]
            \\
            \\Remove rex_html.lua and the line that setup added to init.lua.
            \\remove leaves a rex_html.lua that rex-html did not write.
            \\
            \\Options:
            \\  --json         Print one JSON object: status, directory, removed_file, changed_init.
            \\  -h, --help     Show this help.
            \\
            ,
            .skill =>
            \\Usage: rex-html skill show
            \\
            \\Print the guide that teaches an agent how to use rex-html.
            \\
            \\Options:
            \\  -h, --help     Show this help.
            \\
            ,
        };
    }
};

pub const Render = struct {
    file: []const u8,
    out: []const u8,
    width: u32 = default_width,
    json: bool = false,
};

pub const Text = struct {
    file: []const u8,
    json: bool = false,
};

pub const Command = union(enum) {
    help: Topic,
    version,
    view: []const u8,
    open: []const u8,
    render: Render,
    text: Text,
    /// The value is true for --json.
    setup: bool,
    status: bool,
    remove: bool,
    skill_show,
};

/// Why `parse` failed: the command whose usage to show, and one line for
/// the user.
pub const Problem = struct {
    topic: Topic = .top,
    message: []const u8 = "Invalid arguments.",
};

pub const Error = error{InvalidArguments};

const eql = std.mem.eql;

fn isHelp(arg: []const u8) bool {
    return eql(u8, arg, "--help") or eql(u8, arg, "-h");
}

pub fn parse(args: []const []const u8, problem: *Problem) Error!Command {
    if (args.len == 0) return .{ .help = .top };
    const name = args[0];
    const rest = args[1..];
    if (isHelp(name)) return if (rest.len == 0) .{ .help = .top } else error.InvalidArguments;
    if (eql(u8, name, "--version") or eql(u8, name, "version")) {
        return if (rest.len == 0) .version else error.InvalidArguments;
    }
    if (eql(u8, name, "view")) return .{ .view = try parseFile(.view, "view needs a FILE.", rest, problem) orelse return .{ .help = .view } };
    if (eql(u8, name, "open")) return .{ .open = try parseFile(.open, "open needs a FILE.", rest, problem) orelse return .{ .help = .open } };
    if (eql(u8, name, "setup")) return .{ .setup = try parseJson(.setup, rest, problem) orelse return .{ .help = .setup } };
    if (eql(u8, name, "status")) return .{ .status = try parseJson(.status, rest, problem) orelse return .{ .help = .status } };
    if (eql(u8, name, "remove")) return .{ .remove = try parseJson(.remove, rest, problem) orelse return .{ .help = .remove } };
    if (eql(u8, name, "skill")) {
        problem.topic = .skill;
        if (rest.len == 1 and isHelp(rest[0])) return .{ .help = .skill };
        if (rest.len == 1 and eql(u8, rest[0], "show")) return .skill_show;
        problem.message = "skill needs the word show.";
        return error.InvalidArguments;
    }
    if (eql(u8, name, "render")) return parseRender(rest, problem);
    if (eql(u8, name, "text")) return parseText(rest, problem);
    problem.message = "Unknown command.";
    return error.InvalidArguments;
}

/// The arguments of one command, read from left to right.
const Args = struct {
    rest: []const []const u8,
    problem: *Problem,
    file: ?[]const u8 = null,

    fn next(args: *Args) ?[]const u8 {
        if (args.rest.len == 0) return null;
        defer args.rest = args.rest[1..];
        return args.rest[0];
    }

    /// The value that follows an option such as `--out`.
    fn value(args: *Args, message: []const u8) Error![]const u8 {
        const text = args.next() orelse return args.fail(message);
        if (text.len == 0) return args.fail(message);
        return text;
    }

    /// Keep the one FILE argument. Refuse unknown options and a second file.
    fn positional(args: *Args, arg: []const u8) Error!void {
        if (arg.len == 0 or arg[0] == '-') return args.fail("Unknown option.");
        if (args.file != null) return args.fail("Give one FILE only.");
        args.file = arg;
    }

    fn fail(args: *Args, message: []const u8) Error {
        args.problem.message = message;
        return error.InvalidArguments;
    }
};

/// A command that takes one FILE and no options. Null means help.
fn parseFile(topic: Topic, missing: []const u8, rest: []const []const u8, problem: *Problem) Error!?[]const u8 {
    problem.topic = topic;
    var args: Args = .{ .rest = rest, .problem = problem };
    while (args.next()) |arg| {
        if (isHelp(arg)) return null;
        try args.positional(arg);
    }
    return args.file orelse args.fail(missing);
}

/// A command that takes only --json. Null means help.
fn parseJson(topic: Topic, rest: []const []const u8, problem: *Problem) Error!?bool {
    problem.topic = topic;
    var json = false;
    for (rest) |arg| {
        if (isHelp(arg)) return null;
        if (!eql(u8, arg, "--json")) {
            problem.message = "Unknown option.";
            return error.InvalidArguments;
        }
        json = true;
    }
    return json;
}

fn parseRender(rest: []const []const u8, problem: *Problem) Error!Command {
    problem.topic = .render;
    var args: Args = .{ .rest = rest, .problem = problem };
    var out: ?[]const u8 = null;
    var width: u32 = default_width;
    var json = false;
    while (args.next()) |arg| {
        if (isHelp(arg)) return .{ .help = .render };
        if (eql(u8, arg, "--json")) {
            json = true;
        } else if (eql(u8, arg, "--out")) {
            out = try args.value("--out needs a file name.");
        } else if (eql(u8, arg, "--width")) {
            const text = try args.value("--width needs a number of pixels.");
            width = std.fmt.parseInt(u32, text, 10) catch 0;
            if (width < 100 or width > 10000) return args.fail("--width must be from 100 to 10000.");
        } else try args.positional(arg);
    }
    return .{ .render = .{
        .file = args.file orelse return args.fail("render needs a FILE."),
        .out = out orelse return args.fail("render needs --out PNG."),
        .width = width,
        .json = json,
    } };
}

fn parseText(rest: []const []const u8, problem: *Problem) Error!Command {
    problem.topic = .text;
    var args: Args = .{ .rest = rest, .problem = problem };
    var json = false;
    while (args.next()) |arg| {
        if (isHelp(arg)) return .{ .help = .text };
        if (eql(u8, arg, "--json")) json = true else try args.positional(arg);
    }
    return .{ .text = .{ .file = args.file orelse return args.fail("text needs a FILE."), .json = json } };
}

fn expectParse(expected: Command, args: []const []const u8) !void {
    var problem: Problem = .{};
    try std.testing.expectEqualDeep(expected, try parse(args, &problem));
}

fn expectProblem(topic: Topic, message: []const u8, args: []const []const u8) !void {
    var problem: Problem = .{};
    try std.testing.expectError(error.InvalidArguments, parse(args, &problem));
    try std.testing.expectEqual(topic, problem.topic);
    try std.testing.expectEqualStrings(message, problem.message);
}

test "help is the default and each command has its own help" {
    try expectParse(.{ .help = .top }, &.{});
    try expectParse(.{ .help = .top }, &.{"--help"});
    try expectParse(.{ .help = .top }, &.{"-h"});
    try expectParse(.{ .help = .render }, &.{ "render", "--help" });
    try expectParse(.{ .help = .text }, &.{ "text", "a.html", "-h" });
}

test "version has two forms and takes no arguments" {
    try expectParse(.version, &.{"--version"});
    try expectParse(.version, &.{"version"});
    try expectProblem(.top, "Invalid arguments.", &.{ "--version", "extra" });
    try expectProblem(.top, "Invalid arguments.", &.{ "--help", "--version" });
}

test "unknown commands and options are refused" {
    try expectProblem(.top, "Unknown command.", &.{"--unknown"});
    try expectProblem(.top, "Unknown command.", &.{""});
    try expectProblem(.text, "Unknown option.", &.{ "text", "a.html", "--wide" });
    try expectProblem(.text, "Give one FILE only.", &.{ "text", "a.html", "b.html" });
}

test "view takes one file" {
    try expectParse(.{ .view = "a.html" }, &.{ "view", "a.html" });
    try expectParse(.{ .help = .view }, &.{ "view", "--help" });
    try expectProblem(.view, "view needs a FILE.", &.{"view"});
    try expectProblem(.view, "Unknown option.", &.{ "view", "a.html", "--json" });
}

test "open takes one file" {
    try expectParse(.{ .open = "a.html" }, &.{ "open", "a.html" });
    try expectParse(.{ .help = .open }, &.{ "open", "-h" });
    try expectProblem(.open, "open needs a FILE.", &.{"open"});
}

test "setup, status and remove take only --json" {
    try expectParse(.{ .setup = false }, &.{"setup"});
    try expectParse(.{ .setup = true }, &.{ "setup", "--json" });
    try expectParse(.{ .status = true }, &.{ "status", "--json" });
    try expectParse(.{ .remove = false }, &.{"remove"});
    try expectParse(.{ .help = .remove }, &.{ "remove", "--help" });
    try expectProblem(.setup, "Unknown option.", &.{ "setup", "--force" });
    try expectProblem(.status, "Unknown option.", &.{ "status", "extra" });
}

test "skill has one subcommand" {
    try expectParse(.skill_show, &.{ "skill", "show" });
    try expectParse(.{ .help = .skill }, &.{ "skill", "--help" });
    try expectProblem(.skill, "skill needs the word show.", &.{"skill"});
    try expectProblem(.skill, "skill needs the word show.", &.{ "skill", "setup" });
    try expectProblem(.skill, "skill needs the word show.", &.{ "skill", "show", "extra" });
}

test "render reads its options in any order" {
    try expectParse(.{ .render = .{ .file = "a.html", .out = "a.png" } }, &.{ "render", "a.html", "--out", "a.png" });
    try expectParse(
        .{ .render = .{ .file = "a.html", .out = "a.png", .width = 1000, .json = true } },
        &.{ "render", "--json", "--width", "1000", "--out", "a.png", "a.html" },
    );
    try expectProblem(.render, "render needs a FILE.", &.{ "render", "--out", "a.png" });
    try expectProblem(.render, "render needs --out PNG.", &.{ "render", "a.html" });
    try expectProblem(.render, "--out needs a file name.", &.{ "render", "a.html", "--out" });
    try expectProblem(.render, "--width must be from 100 to 10000.", &.{ "render", "a.html", "--out", "a.png", "--width", "wide" });
    try expectProblem(.render, "--width must be from 100 to 10000.", &.{ "render", "a.html", "--out", "a.png", "--width", "99" });
}

test "text takes one file and an optional --json" {
    try expectParse(.{ .text = .{ .file = "a.html" } }, &.{ "text", "a.html" });
    try expectParse(.{ .text = .{ .file = "a.html", .json = true } }, &.{ "text", "--json", "a.html" });
    try expectProblem(.text, "text needs a FILE.", &.{"text"});
}
