const std = @import("std");

const imports = @import("lint/imports.zig");
const banned = @import("lint/vocabulary.zig");
const cycles = @import("lint/cycles.zig");

pub const LintReport = struct {
    violations: []const []const u8,
    arena: *std.heap.ArenaAllocator,

    pub fn deinit(self: *LintReport) void {
        const child = self.arena.child_allocator;
        self.arena.deinit();
        child.destroy(self.arena);
    }
};

pub fn lint(io: std.Io, allocator: std.mem.Allocator, root: []const u8) !LintReport {
    const arena_ptr = try allocator.create(std.heap.ArenaAllocator);
    arena_ptr.* = std.heap.ArenaAllocator.init(allocator);
    const a = arena_ptr.allocator();

    var violations: std.ArrayList([]const u8) = .empty;

    var production: std.ArrayList(cycles.Source) = .empty;

    var dir = std.Io.Dir.cwd().openDir(io, root, .{ .iterate = true }) catch |err| {
        const msg = try std.fmt.allocPrint(a, "error: cannot open root '{s}': {s}", .{ root, @errorName(err) });
        try violations.append(a, msg);
        return LintReport{ .violations = try violations.toOwnedSlice(a), .arena = arena_ptr };
    };
    defer dir.close(io);

    var walker = try dir.walk(a);
    defer walker.deinit();

    while (try walker.next(io)) |entry| {
        if (entry.kind != .file) continue;
        if (!std.mem.endsWith(u8, entry.path, ".zig")) continue;

        var it = std.mem.tokenizeScalar(u8, entry.path, std.fs.path.sep);
        while (it.next()) |comp| {
            if (std.mem.eql(u8, comp, "fallback")) {
                const msg = try std.fmt.allocPrint(a, "{s}: forbidden 'fallback/' path component", .{entry.path});
                try violations.append(a, msg);
                break;
            }
        }

        const contents = try entry.dir.readFileAlloc(io, entry.basename, a, .limited(8 * 1024 * 1024 + 1));

        if (!imports.isTestFile(entry.basename)) {
            try production.append(a, .{ .path = try a.dupe(u8, entry.path), .contents = contents });
        }

        try banned.scan(a, &violations, entry.path, contents, &banned.table);

        try imports.scanImports(a, &violations, entry.path, contents);
    }

    try cycles.check(a, &violations, production.items);

    return LintReport{ .violations = try violations.toOwnedSlice(a), .arena = arena_ptr };
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const allocator = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());

    // The pipeline every graph diagram shares, then the flowchart syntax on top of it. Each root is
    // linted by the same tables, with paths relative to it.
    const default_roots = [_][]const u8{ "src/core/mermaid/engine", "src/core/mermaid/flowchart" };
    const roots: []const []const u8 = if (args.len >= 2) args[1..] else &default_roots;

    var failed = false;
    for (roots) |root| {
        var probe = std.Io.Dir.cwd().openDir(io, root, .{ .iterate = true }) catch |err| {
            std.debug.print("lint: cannot open root '{s}': {s}\n", .{ root, @errorName(err) });
            std.process.exit(2);
        };
        probe.close(io);

        var report = try lint(io, allocator, root);
        defer report.deinit();
        for (report.violations) |v| std.debug.print("{s}/{s}\n", .{ root, v });
        if (report.violations.len != 0) failed = true;
    }
    std.process.exit(if (failed) 1 else 0);
}

test "lint flags bad fixtures" {
    const allocator = std.testing.allocator;
    var report = try lint(std.testing.io, allocator, "tools/lint_fixtures/bad");
    defer report.deinit();

    var saw_fallback = false;
    var saw_banned = false;
    var saw_cycle = false;
    for (report.violations) |v| {
        if (std.mem.indexOf(u8, v, "dummy.zig") != null and std.mem.indexOf(u8, v, "fallback") != null) saw_fallback = true;
        if (std.mem.indexOf(u8, v, "banned.zig") != null and std.mem.indexOf(u8, v, "codepointWidth") != null) saw_banned = true;
        if (std.mem.indexOf(u8, v, "import cycle among 2 files: cycle_a.zig, cycle_b.zig") != null) saw_cycle = true;
    }
    try std.testing.expect(report.violations.len >= 3);
    try std.testing.expect(saw_fallback);
    try std.testing.expect(saw_banned);
    try std.testing.expect(saw_cycle);
}

test {
    _ = imports;
    _ = banned;
    _ = cycles;
}
