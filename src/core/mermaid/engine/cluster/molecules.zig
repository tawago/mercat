const std = @import("std");
const sketch = @import("../sketch.zig");
const sg = @import("../sem_graph.zig");
const ledger = @import("../base/ledger.zig");
const stitch_sharing = @import("stitch.zig");
const rail_star = @import("../base/rail_star.zig");

pub fn count(graph: sg.SemGraph) u32 {
    var n: u32 = 0;
    for (graph.nodes) |node| n = @max(n, node.molecule + 1);
    return n;
}

pub fn cut(arena: std.mem.Allocator, graph: sg.SemGraph, molecule: u32) error{OutOfMemory}!sg.SemGraph {
    var nodes: std.ArrayListUnmanaged(sg.Node) = .empty;
    for (graph.nodes) |n| if (n.molecule == molecule) try nodes.append(arena, n);
    var edges: std.ArrayListUnmanaged(sg.Edge) = .empty;
    for (graph.edges) |e| if (holds(nodes.items, e.from)) try edges.append(arena, e);
    var out = graph;
    out.nodes = try nodes.toOwnedSlice(arena);
    out.edges = try edges.toOwnedSlice(arena);
    out.arena = null;
    return out;
}

pub fn holds(nodes: []const sg.Node, id: sg.NodeId) bool {
    for (nodes) |n| if (n.id == id) return true;
    return false;
}

pub fn cutPlan(arena: std.mem.Allocator, plan: ledger.BundlePermits, part: sg.SemGraph) error{OutOfMemory}!ledger.BundlePermits {
    const renamed = try arena.alloc(?ledger.CandidateBundleId, plan.groups.len);
    var groups: std.ArrayListUnmanaged(ledger.CandidateBundle) = .empty;
    for (plan.groups, renamed) |g, *to| {
        to.* = null;
        if (!holds(part.nodes, g.pivot)) continue;
        to.* = @intCast(groups.items.len);
        var kept = g;
        kept.id = to.*.?;
        try groups.append(arena, kept);
    }
    var memberships: std.ArrayListUnmanaged(ledger.BundleMembership) = .empty;
    for (plan.memberships) |m| {
        if (part.edgeById(m.edge) == null) continue;
        try memberships.append(arena, .{ .edge = m.edge, .source_group = rename(renamed, plan.groups, m.source_group), .target_group = rename(renamed, plan.groups, m.target_group) });
    }
    var out = plan;
    out.groups = try groups.toOwnedSlice(arena);
    out.memberships = try memberships.toOwnedSlice(arena);
    return out;
}

fn rename(renamed: []const ?ledger.CandidateBundleId, groups: []const ledger.CandidateBundle, id: ?ledger.CandidateBundleId) ?ledger.CandidateBundleId {
    const g = id orelse return null;
    for (groups, renamed) |group, to| if (group.id == g) return to;
    return null;
}

pub const Part = struct { sketch: sketch.Sketch, first: i32 };

fn lead(r: sketch.Rect, dir: sketch.Direction) i32 {
    return switch (dir) {
        .TD => r.y,
        .BT => r.bottom(),
        .LR => r.x,
        .RL => r.right(),
    };
}

pub fn firstLine(s: sketch.Sketch, firsts: []const sg.NodeId) i32 {
    var line: ?i32 = null;
    for (s.nodes) |p| {
        if (std.mem.indexOfScalar(sg.NodeId, firsts, p.id) == null) continue;
        const at = lead(p.rect, s.direction);
        line = if (line) |l| (if (s.direction == .TD or s.direction == .LR) @min(l, at) else @max(l, at)) else at;
    }
    return line orelse lead(s.bbox, s.direction);
}

pub const Box = struct { across: u32, along: u32, rise: i32 };

fn boxOf(p: Part) Box {
    const b = p.sketch.bbox;
    const dir = p.sketch.direction;
    const upright = dir == .TD or dir == .BT;
    const rise = p.first - lead(b, dir);
    return .{ .across = if (upright) b.w else b.h, .along = if (upright) b.h else b.w, .rise = if (dir == .TD or dir == .LR) rise else -rise };
}

pub fn arrange(arena: std.mem.Allocator, boxes: []const Box, blank: u32, width: u32, wraps: bool) error{OutOfMemory}![]sketch.Point {
    const at = try arena.alloc(sketch.Point, boxes.len);
    const gap: i32 = @intCast(blank);
    var row_start: usize = 0;
    var floor: i32 = 0;
    var first_row = true;
    while (row_start < boxes.len) {
        var row_end = row_start + 1;
        var cursor: i32 = @intCast(boxes[row_start].across);
        while (row_end < boxes.len) : (row_end += 1) {
            const next = cursor + gap + @as(i32, @intCast(boxes[row_end].across));
            if (wraps and next > @as(i32, @intCast(width))) break;
            cursor = next;
        }
        var line: i32 = std.math.minInt(i32);
        for (boxes[row_start..row_end]) |b| line = @max(line, (if (first_row) 0 else floor + gap) + b.rise);
        var x: i32 = 0;
        for (boxes[row_start..row_end], at[row_start..row_end]) |b, *p| {
            p.* = .{ .x = x, .y = line - b.rise };
            x += @as(i32, @intCast(b.across)) + gap;
        }
        for (boxes[row_start..row_end], at[row_start..row_end]) |b, p| floor = @max(floor, p.y + @as(i32, @intCast(b.along)));
        row_start = row_end;
        first_row = false;
    }
    return at;
}

pub fn join(arena: std.mem.Allocator, parts: []const Part, blank: u32) error{OutOfMemory}!sketch.Sketch {
    const direction = parts[0].sketch.direction;
    const budget = parts[0].sketch.budget;
    const boxes = try arena.alloc(Box, parts.len);
    for (parts, boxes) |p, *b| b.* = boxOf(p);
    const wraps = direction == .TD or direction == .BT;
    const at = try arena.alloc(sketch.Point, parts.len);
    for (try arrange(arena, boxes, blank, budget.max_width, wraps), boxes, at) |c, b, *p| p.* = switch (direction) {
        .TD => c,
        .BT => .{ .x = c.x, .y = -(c.y + @as(i32, @intCast(b.along))) },
        .LR => .{ .x = c.y, .y = c.x },
        .RL => .{ .x = -(c.y + @as(i32, @intCast(b.along))), .y = c.x },
    };
    var min: sketch.Point = at[0];
    for (at) |p| min = .{ .x = @min(min.x, p.x), .y = @min(min.y, p.y) };

    var out: sketch.Parts = .{};
    var claims: std.ArrayListUnmanaged(rail_star.RailClaim) = .empty;
    var joins: std.ArrayListUnmanaged(stitch_sharing.PieceBundles) = .empty;
    var fused: std.ArrayListUnmanaged([]const ledger.EdgeId) = .empty;
    var diagnostics: std.ArrayListUnmanaged(sketch.Diagnostic) = .empty;
    const rects = try arena.alloc(sketch.Rect, parts.len);
    var right: i32 = 0;
    var bottom: i32 = 0;
    for (parts, at, rects) |p, start, *r| {
        const b = p.sketch.bbox;
        r.* = .{ .x = start.x - min.x, .y = start.y - min.y, .w = b.w, .h = b.h };
        right = @max(right, r.right());
        bottom = @max(bottom, r.bottom());
        const s = try p.sketch.moved(arena, .{ .dx = r.x - b.x, .dy = r.y - b.y });
        try out.nodes.appendSlice(arena, s.nodes);
        try out.addInk(arena, s);
        try out.bundles.appendSlice(arena, s.sharing.bundles);
        try claims.appendSlice(arena, s.sharing.claims);
        try joins.append(arena, .{ .bundles = s.sharing.realized });
        try fused.appendSlice(arena, s.sharing.realized.fused);
        for (s.diagnostics) |d| if (d != .width_overflow) try diagnostics.append(arena, d);
    }
    var joined = out.into(parts[0].sketch);
    joined.bbox = .{ .x = 0, .y = 0, .w = @intCast(right), .h = @intCast(bottom) };
    if (joined.bbox.w > budget.max_width) try diagnostics.append(arena, .width_overflow);
    joined.sharing.realized = try stitch_sharing.merge(arena, joins.items);
    joined.sharing.realized.fused = fused.items;
    for (claims.items, 1..) |*c, id| c.id = @intCast(id);
    joined.sharing.claims = claims.items;
    joined.diagnostics = diagnostics.items;
    joined.molecules = rects;
    return joined;
}
