// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const base = comptime std.mem.trim(u8, @embedFile("VERSION"), " \r\n\t");
    const version = b.option([]const u8, "version", "Embedded CLI version (Make supplies the commit count)") orelse base ++ ".0-unknown";
    const options = b.addOptions();
    options.addOption([]const u8, "version", version);

    const module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        // Debug symbols name object files in the cache, with their times.
        // A release without them has the same bytes on each build.
        .strip = optimize != .debug,
    });
    module.addOptions("build_options", options);
    // WebKit has no C interface. One Objective-C file wraps it in C functions.
    module.addCSourceFile(.{ .file = b.path("src/render.m"), .flags = &.{"-fobjc-arc"} });
    module.addIncludePath(b.path("src"));
    module.linkSystemLibrary("objc", .{});
    for ([_][]const u8{ "Foundation", "AppKit", "WebKit", "ImageIO", "CoreGraphics" }) |framework| {
        module.linkFramework(framework, .{});
    }
    const exe = b.addExecutable(.{ .name = "rex-html", .root_module = module });
    b.installArtifact(exe);

    // Zig's unused-variable, type, and other static diagnostics are errors.
    // Compile without installing an artifact during normal checks.
    const check = b.step("check", "Compile the CLI and tests without installing");
    check.dependOn(&exe.step);
    const unit = b.addTest(.{ .root_module = module });
    check.dependOn(&unit.step);

    const tests = b.step("test", "Run unit tests and CLI contract checks");
    tests.dependOn(&b.addRunArtifact(unit).step);
    const version_check = b.addRunArtifact(exe);
    version_check.addArg("--version");
    version_check.expectStdOutEqual(b.fmt("{s}\n", .{version}));
    version_check.expectStdErrEqual("");
    tests.dependOn(&version_check.step);

    const help_check = b.addRunArtifact(exe);
    help_check.addArg("--help");
    help_check.expectStdOutMatch("Usage: rex-html");
    help_check.expectStdOutMatch("--version");
    help_check.expectStdErrEqual("");
    tests.dependOn(&help_check.step);

    const invalid_check = b.addRunArtifact(exe);
    invalid_check.addArg("--unknown");
    invalid_check.expectExitCode(2);
    invalid_check.expectStdOutEqual("");
    invalid_check.expectStdErrMatch("Usage: rex-html");
    tests.dependOn(&invalid_check.step);

    const append_check = b.addSystemCommand(&.{"bash"});
    append_check.addFileArg(b.path("scripts/test-append.sh"));
    append_check.addArtifactArg(exe);
    append_check.addArg(version);
    tests.dependOn(&append_check.step);

    // Run the real executable on the fixtures and read what it writes.
    const cli_check = b.addSystemCommand(&.{"python3"});
    cli_check.addFileArg(b.path("tests/test-cli.py"));
    cli_check.addArtifactArg(exe);
    cli_check.addDirectoryArg(b.path("tests/fixtures"));
    tests.dependOn(&cli_check.step);

    // The installer, with a release directory on this machine. No network.
    const install_check = b.addSystemCommand(&.{"bash"});
    install_check.addFileArg(b.path("tests/test-install.sh"));
    install_check.addFileArg(b.path("install.sh"));
    tests.dependOn(&install_check.step);

    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    b.step("run", "Run the CLI; pass arguments after --").dependOn(&run.step);
}
