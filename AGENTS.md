# rex-html conventions

rex-html is a command-line tool (CLI) that shows HTML files as pictures in a terminal.
Read README.md before you change the workflow.
Read [Zig CLI principles](docs/cli-principles.md) for the target behavior of the tool.
Read [Design decisions](docs/decisions.md) before you change the design.

- Use Zig 0.17 and its standard library. Do not install tools from normal targets.
- Keep `src/render.m` as the only Objective-C file. WebKit has no C interface. Everything else is Zig.
- Keep the tool free of configuration. Detect the pane size and the Rex environment.
- Run `make format`, `make check`, and `make test` after edits. Run `make test-rex` after a change to the viewer or to the Rex setup.
- Keep `build` dependent on both `check` and `test`. Artifact creation belongs in its recipe, after those gates.
- Keep each action target's `.PHONY` declaration directly above its rule.
- Store only major.minor in VERSION. The release patch is the full Git HEAD commit count.
- Keep argument parsing in `src/cli.zig`, separate from process I/O. Test argument rules with Zig tests. Test output and exit status through the executable.
- Tests never read or change `~/.config/rex` and never touch a live Rex session. `tests/test-rex.py` starts a private Rex server in a temporary directory.
- Never publish, push, or deploy from checks, tests, builds, installation, or local release.
