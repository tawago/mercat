const std = @import("std");
const sketch_mod = @import("sketch.zig");
const candidates = @import("candidates.zig");
const raster = @import("raster.zig");
const select = @import("select.zig");
const parse = @import("parse.zig").parse;

fn unshare(a: std.mem.Allocator, g: *@import("sem_graph.zig").SemGraph) !void {
    g.sharing_by_place = false;
    g.plain_base = true;
    g.plain_member_base = true;
    g.one_rail_line = true;
    g.related_divergent_apart = true;
    g.degradation = .{ .unshare_strays = true, .omit_cut_loops = true, .omit_cluster_boundaries = true };
    const edges = try a.dupe(@import("sem_graph.zig").Edge, g.edges);
    for (edges) |*e| {
        e.share_key = null;
        e.fusion_closed = true;
    }
    g.edges = edges;
}

fn expectUnshared(a: std.mem.Allocator, source: []const u8, max_width: u32) !void {
    var g = try parse(a, source);
    try std.testing.expect(g.sharing_by_place);
    try unshare(a, &g);
    const list = try candidates.list(a, g, max_width);
    try std.testing.expect(list.len != 0);
    for (list) |c| {
        try expectCandidateUnshared(a, c.sketch);
    }
}

fn expectCandidateUnshared(a: std.mem.Allocator, s: sketch_mod.Sketch) !void {
    try std.testing.expectEqual(@as(usize, 0), s.rails.len);
    try std.testing.expectEqual(@as(usize, 0), s.sharing.realized.selected_bundles.len);
    for (s.sharing.bundles) |b| try std.testing.expect(b.origin != .port_share);

    var ports: std.ArrayListUnmanaged(sketch_mod.Port) = .empty;
    for (s.edges) |e| {
        if (e.kind == .invisible) continue;
        for ([2]sketch_mod.Port{ e.port_from, e.port_to }) |p| {
            for (ports.items) |q| {
                try std.testing.expect(!(q.node == p.node and q.side == p.side and q.offset == p.offset));
            }
            try ports.append(a, p);
        }
    }

    const report = try raster.rasterize(a, s, .bridge);
    for (report.lattice.cells) |cell| switch (cell.occupant) {
        .edge_segment => |seg| try std.testing.expect(seg.cohabit != .joined),
        else => {},
    };
}

test "an unshared graph draws no rail, bundle or shared port in any candidate" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const sources = [_][]const u8{
        "flowchart TD\n  P --> A\n  P --> B\n  P --> C\n  P --> D\n",
        "flowchart TD\n  A --> Q\n  B --> Q\n  C --> Q\n",
        "flowchart TD\n  P --> A\n  P --> B\n  A --> Q\n  B --> Q\n  P --> Q\n",
        "flowchart TD\n  A --> B\n  B --> C\n  C --> D\n  D --> A\n  C --> A\n  D --> B\n",
        "flowchart TD\n  A --> B\n  B --> B\n  A -->|yes| C\n  A -->|no| D\n",
        "flowchart LR\n  P --> A\n  P --> B\n  P --> C\n  A --> Z\n  B --> Z\n  C --> Z\n",
        "flowchart BT\n  P --> A\n  P --> B\n  P --> C\n",
        "flowchart TD\n  P --- A\n  P --- B\n  P -.- C\n  P o--o D\n",
    };
    for (sources) |src| {
        try expectUnshared(a, src, 120);
        try expectUnshared(a, src, 30);
    }
}

test "the same fan drawn licensed shares ink" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const g = try parse(a, "flowchart TD\n  P --> A\n  P --> B\n  P --> C\n  P --> D\n");
    var railed = false;
    for (try candidates.list(a, g, 120)) |c| railed = railed or c.sketch.rails.len != 0;
    try std.testing.expect(railed);
}

test "an unshared graph has no motif-packed candidates" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var g = try parse(a, "flowchart TD\n  R --> A1\n  R --> B1\n  A1 --> A2\n  B1 --> B2\n  A2 --> J\n  B2 --> J\n");
    try unshare(a, &g);
    const plan = (try select.resolvePermits(a, g)).plan;
    try std.testing.expectEqual(@as(usize, 0), (try select.packedCandidates(a, g, &plan, 80)).len);
}

test "an unshared clustered graph licenses no shared port and draws its crossings from ports of their own" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const sources = [_][]const u8{
        "flowchart TD\n  subgraph S\n    A --> B\n  end\n  A --> C\n  A -.-> D\n",
        "flowchart LR\n  subgraph S\n    A --> B\n  end\n  A --> C\n  A -.-> D\n",
        "flowchart TD\n  subgraph S\n    A --> B\n  end\n  subgraph T\n    C --> D\n  end\n  A --> C\n  B --> C\n",
    };
    for (sources) |src| for ([_]u32{ 120, 40 }) |width| {
        var g = try parse(a, src);
        try unshare(a, &g);
        const list = try candidates.list(a, g, width);
        for (list) |c| for (c.sketch.sharing.bundles) |b| try std.testing.expect(b.origin != .port_share);
        try expectCandidateUnshared(a, list[try candidates.choose(a, g, list, .bridge)].sketch);
    };
}
