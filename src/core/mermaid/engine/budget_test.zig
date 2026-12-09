const std = @import("std");
const kit = @import("../kit_test.zig");
const ledger = @import("base/ledger.zig");
const budget = @import("budget.zig");
const sem_graph = @import("sem_graph.zig");
const Rung = budget.Rung;
const hasWidthOverflow = budget.hasWidthOverflow;
const no_permits: ledger.BundlePermits = .{ .policy = .joined };

fn firstFit(a: std.mem.Allocator, src: []const u8, width: u32) !budget.Candidate {
    const g = try kit.graph(src);
    return budget.firstFit(try budget.enumerate(a, g, &no_permits, width));
}

test "switch_direction does not fit when rotation also overflows; declared direction kept" {
    defer @import("../kit_test.zig").reset();
    const result = try firstFit(kit.arena(), "graph LR\nA[aaaaaa]-->B[bbbbbb]-->C[cccccc]-->D[dddddd]-->E[eeeeee]\n", 4);
    try std.testing.expectEqual(Rung.truncate, result.rung);
    try std.testing.expectEqual(sem_graph.Direction.LR, result.sketch.direction);
}

test "a deep LR chain first fits at switch_direction" {
    defer @import("../kit_test.zig").reset();
    const result = try firstFit(kit.arena(), "graph LR\nA[Alpha]-->B[Bravo]-->C[Charlie]-->D[Delta]-->E[Echo]" ++ "-->F[Foxtrot]-->G[Golf]-->H[Hotel]\n", 40);
    try std.testing.expectEqual(Rung.switch_direction, result.rung);
    try std.testing.expect(!hasWidthOverflow(result.sketch.diagnostics));
}

test "run returns exactly the requested rung, fitting or not" {
    defer @import("../kit_test.zig").reset();
    const a = kit.arena();
    const g = try kit.graph("graph LR\nA[Alpha]-->B[Bravo]-->C[Charlie]-->D[Delta]-->E[Echo]" ++ "-->F[Foxtrot]-->G[Golf]-->H[Hotel]\n");
    const forced = try budget.run(a, g, &no_permits, 40, .natural, .raw);
    try std.testing.expectEqual(Rung.natural, forced.rung);
    try std.testing.expectEqual(sem_graph.Direction.LR, forced.sketch.direction);
    try std.testing.expect(hasWidthOverflow(forced.sketch.diagnostics));
    const g2 = try kit.graph("graph TD\nA-->B\n");
    const rotated = try budget.run(a, g2, &no_permits, 120, .switch_direction, .raw);
    try std.testing.expectEqual(Rung.switch_direction, rotated.rung);
    try std.testing.expectEqual(sem_graph.Direction.LR, rotated.sketch.direction);
}

test "every degenerate graph has a first fit at every width" {
    defer @import("../kit_test.zig").reset();
    const graphs = [_][]const u8{ "graph TD\nA\n", "graph TD\nA\nB\n", "graph LR\nA-->B\n", "graph TD\nA-->B\nC-->D\n" };
    for (graphs) |src| {
        for ([_]u32{ 1, 4, 40, 120 }) |w| _ = try firstFit(kit.arena(), src, w);
    }
}

test "a ladder walked in order keeps every earlier step and switches between top-down and left-right only" {
    defer @import("../kit_test.zig").reset();
    const a = kit.arena();
    var g = try kit.graph("graph RL\nA[Alpha Bravo Charlie]-->B[Delta Echo Foxtrot]\n");
    const scored = try budget.enumerate(a, g, &no_permits, 12);
    try std.testing.expectEqual(@as(usize, 5), scored.len);
    try std.testing.expectEqual(sem_graph.Direction.BT, scored[@backingInt(Rung.switch_direction)].sketch.direction);
    g.degradation.walk = .in_order;
    const steps = try budget.enumerate(a, g, &no_permits, 12);
    try std.testing.expectEqual(@as(usize, 6), steps.len);
    const want = [_]struct { Rung, sem_graph.Direction }{
        .{ .natural, .RL },          .{ .tight, .RL },    .{ .wrap_labels, .RL },
        .{ .switch_direction, .TD }, .{ .truncate, .RL }, .{ .truncate, .TD },
    };
    for (steps, want) |c, w| {
        try std.testing.expectEqual(w[0], c.rung);
        try std.testing.expectEqual(w[1], c.sketch.direction);
    }
    for (steps[@backingInt(Rung.wrap_labels)..]) |c| for (c.sketch.nodes) |n| try std.testing.expect(n.lines.len > 1);
}
