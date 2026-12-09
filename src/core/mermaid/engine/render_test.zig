const std = @import("std");
const kit = @import("../kit_test.zig");
const prim = @import("prim");
const ledger = @import("base/ledger.zig");
const ladder = @import("budget.zig");
const entry = @import("../flowchart/entry.zig");
const select = @import("select.zig");
const sem_graph = @import("sem_graph.zig");
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

fn natural(graph: sem_graph.SemGraph, width: u32) !@import("sketch.zig").Sketch {
    const result = try select.resolvePermits(kit.arena(), graph);
    return (try ladder.run(kit.arena(), graph, &result.plan, width, .natural, .raw)).sketch;
}

test "V-D-IR-07: a clustered graph's bundles ride piece plans; the root plan stays skipped" {
    defer @import("../kit_test.zig").reset();
    const graph = try kit.graph("flowchart TD\nsubgraph S\n  A --> B\nend\nB --> C\n");
    try expect((try select.resolvePermits(kit.arena(), graph)).plan.scope == .skipped_clustered);
    const realized = (try natural(graph, 120)).sharing.realized;
    try expectEqual(@as(usize, 0), realized.selected_bundles.len);
    try expectEqual(@as(usize, 2), realized.memberships.len);
    try expect(realized.memberships[1].source == null and realized.memberships[1].target == null);
    const flat = try select.resolvePermits(kit.arena(), try kit.graph("flowchart TD\nA --> B\nA --> C\n"));
    try expect(flat.plan.isFlat());
    try expectEqual(@as(usize, 1), flat.plan.groups.len);
}

test "cluster unification: a subgraph-internal fan-in realizes a rail" {
    defer @import("../kit_test.zig").reset();
    const bundles = (try natural(try kit.graph("flowchart TD\nsubgraph S\n  A --> C\n  B --> C\nend\n"), 80)).sharing.realized.selected_bundles;
    try expectEqual(@as(usize, 1), bundles.len);
    try expectEqual(@as(usize, 2), bundles[0].members.len);
}

test "cluster unification: two subgraph rails keep their own members through nonzero stitch bases" {
    defer @import("../kit_test.zig").reset();
    const s = try natural(try kit.graph("flowchart TD\nsubgraph S\n  A --> C\n  B --> C\nend\nsubgraph T\n  D --> F\n  E --> F\nend\n"), 80);
    const bundles = s.sharing.realized.selected_bundles;
    try expectEqual(@as(usize, 2), bundles.len);
    try expectEqual(@as(usize, 2), s.rails.len);
    for (bundles) |j| {
        try expectEqual(@as(usize, 2), j.members.len);
        var matched = false;
        for (s.rails) |rail| matched = matched or (rail.taps.len == 2 and ledger.containsEdge(j.members, rail.taps[0].edge) and ledger.containsEdge(j.members, rail.taps[1].edge) and rail.taps[0].edge != rail.taps[1].edge);
        try expect(matched);
    }
    try expect(bundles[0].members[0] != bundles[1].members[0]);
    try expect(bundles[0].members[1] != bundles[1].members[1]);
}

fn chooseAt(a: std.mem.Allocator, source: []const u8, width: u32) !select.Chosen {
    const graph = try kit.graph(source);
    const plan = try a.create(ledger.BundlePermits);
    plan.* = (try select.resolvePermits(a, graph)).plan;
    return select.choose(a, graph, plan, width, .bridge);
}

test "declared identity: a clustered self-loop keeps its declared ends' names after joining" {
    defer @import("../kit_test.zig").reset();
    const source = "flowchart TD\nA --> X\nsubgraph S\n  P --> Q\n  Q --> Q\nend\nX --> P\nA --> C\nA --> D\n";
    const graph = try kit.graph(source);
    const s = (try chooseAt(kit.arena(), source, 120)).cand.sketch;
    var loops: usize = 0;
    for (s.edges) |e| {
        const declared = graph.edgeById(e.origin).?;
        if (e.from != e.to) continue;
        loops += 1;
        for ([_]sem_graph.NodeId{ declared.from, declared.to, e.from }) |id| try std.testing.expectEqualStrings("Q", graph.nodeById(id).?.raw_id);
        try expectEqual(e.origin, e.id);
    }
    try expectEqual(@as(usize, 1), loops);
    for (s.rails) |rail| for (rail.taps) |tap| try expect(graph.edgeById(tap.origin) != null);
}

fn framedRow(g: kit.Grid, y: usize, lo: usize, hi: usize) bool {
    var x = lo;
    while (x > 0 and g.at(x - 1, y) == ' ') x -= 1;
    var r = hi;
    while (r < g.rows[y].len and g.at(r, y) == ' ') r += 1;
    return x > 0 and g.at(x - 1, y) == '│' and g.at(r, y) == '│';
}

test "crossing label room: a back edge into the subgraph leaves a labelled forward arrival its room" {
    defer @import("../kit_test.zig").reset();
    const a = kit.arena();
    for ([_][]const u8{ "B", "C" }) |back_to| {
        const source = try std.fmt.allocPrint(a, "flowchart TD\n  subgraph S[Work]\n    B[Shape] --> C[Check]\n  end\n  A[Input] -->|verified| B\n  C --> D[Output]\n  D --> {s}\n", .{back_to});
        const g = try kit.Grid.of((try entry.render(a, source, .{ .max_width = 90 })).output);
        const p = g.find("verified") orelse return error.LabelNotDrawn;
        const run = p.x + (8 - 1) / 2;
        try expect(framedRow(g, p.y, p.x, p.x + 8));
        try expectEqual(@as(u21, '│'), g.at(run, p.y + 1));
        try expectEqual(@as(u21, '▼'), g.at(run, p.y + 2));
    }
}

test "back-edge tracks follow span, not the order the edges are written" {
    defer @import("../kit_test.zig").reset();
    const a = kit.arena();
    const head = "flowchart LR\n  A --> B --> C --> D --> E --> F\n";
    const one = (try entry.render(a, head ++ "  F --> E\n  F --> B\n  F --> D\n  F --> C\n", .{ .max_width = 120 })).output;
    const two = (try entry.render(a, head ++ "  F --> C\n  F --> D\n  F --> B\n  F --> E\n", .{ .max_width = 120 })).output;
    try std.testing.expectEqualStrings(one, two);
}

fn runText(text: []const u8, run: prim.ColourRun) []const u8 {
    return text[run.start..][0..run.len];
}

test "colour directives change no painted byte and colour the marked node and edge in every layout path" {
    defer @import("../kit_test.zig").reset();
    const a = kit.arena();
    const red: prim.Rgb = .{ .r = 0xff, .g = 0, .b = 0 };
    const blue: prim.Rgb = .{ .r = 0, .g = 0, .b = 0xff };
    const Case = struct { plain: []const u8, coloured: []const u8 };
    const cases = [_]Case{
        .{ .plain = "flowchart TD\nQz --> B\nB --> C\n", .coloured = "flowchart TD\nQz:::k --> B\nB --> C\n" },
        .{ .plain = "flowchart TD\nsubgraph S\nQz --> B\nend\nB --> C\n", .coloured = "flowchart TD\nsubgraph S\nQz:::k --> B\nend\nB --> C\n" },
        .{ .plain = "flowchart LR\nQz --> B --> C\n", .coloured = "flowchart LR\nQz:::k --> B --> C\n" },
        .{ .plain = "flowchart BT\nQz --> B --> C\n", .coloured = "flowchart BT\nQz:::k --> B --> C\n" },
        .{ .plain = "flowchart TD\nQz --> B1 --> C1\nQz --> B2 --> C2\n", .coloured = "flowchart TD\nQz:::k --> B1 --> C1\nQz --> B2 --> C2\n" },
    };
    for (cases) |case| {
        const tail = "classDef k stroke:#f00\nlinkStyle 0 stroke:#00f\n";
        const coloured_src = try std.mem.concat(a, u8, &.{ case.coloured, tail });
        const plain = try entry.render(a, case.plain, .{ .max_width = 80 });
        const coloured = try entry.render(a, coloured_src, .{ .max_width = 80 });
        try expect(!coloured.is_fallback);
        try std.testing.expectEqualStrings(plain.output, coloured.output);
        try expectEqual(@as(usize, 0), plain.runs.len);
        var label_red = false;
        var edge_blue = false;
        for (coloured.runs) |run| {
            const text = runText(coloured.output, run);
            if (std.meta.eql(run.rgb, red) and std.mem.indexOf(u8, text, "Qz") != null) label_red = true;
            if (std.meta.eql(run.rgb, blue)) edge_blue = true;
        }
        try expect(label_red);
        try expect(edge_blue);
    }
}

test "motif-packed candidates keep the outlines and edge colours" {
    defer @import("../kit_test.zig").reset();
    const a = kit.arena();
    const g = try kit.graph("flowchart TD\nQz:::k --> B1 --> C1\nQz --> B2 --> C2\nclassDef k stroke:#f00\nlinkStyle 3 stroke:#00f\n");
    const permits = try select.resolvePermits(a, g);
    const packed_cands = try select.packedCandidates(a, g, &permits.plan, 80);
    try expect(packed_cands.len != 0);
    for (packed_cands) |cand| {
        var outlined: usize = 0;
        for (cand.sketch.nodes) |np| {
            if (np.outline != null) outlined += 1;
        }
        try expectEqual(@as(usize, 1), outlined);
        try expectEqual(@as(usize, 4), cand.sketch.edge_colours.len);
    }
}

test "a parsed graph rendered directly paints the same bytes and colour runs as its source" {
    defer @import("../kit_test.zig").reset();
    const a = kit.arena();
    const sources = [_][]const u8{
        "flowchart TD\nA --> B\nA --> C\nA --> D\n",
        "flowchart TD\nB --> D\nC --> D\nE --> D\n",
        "flowchart TD\nsubgraph S\n  A --> C\n  B --> C\nend\nC --> X\n",
        "flowchart TD\nA --> B --> C\nC --> A\n",
        "flowchart LR\nA --> A\nA --> B\n",
        "flowchart TD\nA -->|yes| B\nA -->|no| C\n",
        "flowchart BT\nQz:::k --> B --> C\nclassDef k stroke:#f00\nlinkStyle 1 stroke:#00f\n",
    };
    for (sources) |src| {
        for ([_]u32{ 40, 120 }) |w| {
            const via_source = try entry.render(a, src, .{ .max_width = w });
            const via_graph = try entry.renderGraph(a, try kit.graph(src), .{ .max_width = w });
            try expect(!via_graph.is_fallback);
            try std.testing.expectEqualStrings(via_source.output, via_graph.output);
            try expectEqual(via_source.width, via_graph.width);
            try expectEqual(via_source.height, via_graph.height);
            try expectEqual(via_source.runs.len, via_graph.runs.len);
            for (via_source.runs, via_graph.runs) |x, y| try expect(std.meta.eql(x, y));
        }
    }
}

fn compartmentGraph(direction: sem_graph.Direction) sem_graph.SemGraph {
    const nodes = &[_]sem_graph.Node{
        .{ .id = 0, .raw_id = "Animal", .label = "Animal\n+age: Int\n+eat() Bool", .shape = .rect, .classes = &.{}, .cluster = null, .compartment_starts = &.{ 1, 2 } },
        .{ .id = 1, .raw_id = "Dog", .label = "Dog\n+bark()", .shape = .rect, .classes = &.{}, .cluster = null, .compartment_starts = &.{1} },
    };
    const edges = &[_]sem_graph.Edge{.{ .id = 0, .from = 0, .to = 1, .kind = .solid, .arrow_from = .none, .arrow_to = .filled, .label = null }};
    return .{ .direction = direction, .nodes = nodes, .edges = edges, .clusters = &.{}, .classes = &.{}, .arena = null };
}

test "a graph with compartments draws its separators and keeps them under the head in both vertical directions" {
    defer @import("../kit_test.zig").reset();
    const a = kit.arena();
    const td = try entry.renderGraph(a, compartmentGraph(.TD), .{ .max_width = 80 });
    try std.testing.expectEqualStrings(
        \\┌─────────────┐
        \\│   Animal    │
        \\├─────────────┤
        \\│ +age: Int   │
        \\├─────────────┤
        \\│ +eat() Bool │
        \\└──────┬──────┘
        \\       │
        \\       ▼
        \\  ┌─────────┐
        \\  │   Dog   │
        \\  ├─────────┤
        \\  │ +bark() │
        \\  └─────────┘
    , std.mem.trimEnd(u8, td.output, "\n"));
    const bt = try entry.renderGraph(a, compartmentGraph(.BT), .{ .max_width = 80 });
    try std.testing.expectEqualStrings(
        \\  ┌─────────┐
        \\  │   Dog   │
        \\  ├─────────┤
        \\  │ +bark() │
        \\  └─────────┘
        \\       ▲
        \\       │
        \\┌──────┴──────┐
        \\│   Animal    │
        \\├─────────────┤
        \\│ +age: Int   │
        \\├─────────────┤
        \\│ +eat() Bool │
        \\└─────────────┘
    , std.mem.trimEnd(u8, bt.output, "\n"));
}
