const std = @import("std");
const sketch = @import("../sketch.zig");
const sg = @import("../sem_graph.zig");
const ledger = @import("../base/ledger.zig");
const stitch_sharing = @import("stitch_sharing.zig");
const rail_star = @import("../base/rail_star.zig");
const bundle_mod = @import("../base/bundle.zig");

/// How many molecule nodes the part holds.
pub fn count(graph: sg.SemGraph) u32 {
    var n: u32 = 0;
    for (graph.nodes) |node| n = @max(n, node.molecule + 1);
    return n;
}

/// The part's Graph cut to one molecule nodes: its nodes and the edges between them, in the
/// part's order. Edge names, and the tables they index, stay as they are.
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

/// A flat plan, naming edges and nodes by name, cut to the nodes of one molecule nodes: the
/// groups pivoting on them, numbered again in order, and the memberships of their edges.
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

/// One molecule nodes laid out alone, and where its earliest layer begins along the flow: the
/// top of its first boxes in top-down, their bottom in bottom-up, their left side in
/// left-right, their right side in right-left.
pub const Part = struct {
    sketch: sketch.Sketch,
    first: i32,
};

/// Where the earliest layer of a Layout begins along the flow, read off the boxes of `firsts`.
pub fn firstLine(s: sketch.Sketch, firsts: []const sg.NodeId) i32 {
    var line: ?i32 = null;
    for (s.nodes) |p| {
        if (std.mem.indexOfScalar(sg.NodeId, firsts, p.id) == null) continue;
        const at = switch (s.direction) {
            .TD => p.rect.y,
            .BT => p.rect.bottom(),
            .LR => p.rect.x,
            .RL => p.rect.right(),
        };
        line = if (line) |l| switch (s.direction) {
            .TD, .LR => @min(l, at),
            .BT, .RL => @max(l, at),
        } else at;
    }
    return line orelse switch (s.direction) {
        .TD => s.bbox.y,
        .BT => s.bbox.bottom(),
        .LR => s.bbox.x,
        .RL => s.bbox.right(),
    };
}

/// A rectangle read with the flow running down: `across` from the left, `along` from the top.
pub const Box = struct {
    across: u32,
    along: u32,
    rise: i32,
};

fn boxOf(p: Part) Box {
    const b = p.sketch.bbox;
    return switch (p.sketch.direction) {
        .TD => .{ .across = b.w, .along = b.h, .rise = p.first - b.y },
        .BT => .{ .across = b.w, .along = b.h, .rise = b.bottom() - p.first },
        .LR => .{ .across = b.h, .along = b.w, .rise = p.first - b.x },
        .RL => .{ .across = b.h, .along = b.w, .rise = b.right() - p.first },
    };
}

/// Where each rectangle starts, read with the flow running down: side by side across the flow,
/// `blank` cells apart, the first boxes of a row level; a row wraps, as words do, when the next
/// would pass `width`, and then begins `blank` cells past every rectangle before it. Rows wrap
/// only when `wraps`.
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

/// The molecule nodes of one part put together, in their order: side by side across the flow,
/// `blank` cells apart, the first boxes level, wrapping in top-down and bottom-up when the next
/// would pass the width. Each keeps its own drawing, moved whole.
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

    var out = Joined{ .arena = arena };
    const rects = try arena.alloc(sketch.Rect, parts.len);
    var right: i32 = 0;
    var bottom: i32 = 0;
    for (parts, at, rects) |p, start, *r| {
        const b = p.sketch.bbox;
        r.* = .{ .x = start.x - min.x, .y = start.y - min.y, .w = b.w, .h = b.h };
        right = @max(right, r.right());
        bottom = @max(bottom, r.bottom());
        try out.add(p.sketch, r.x - b.x, r.y - b.y);
    }
    const bbox: sketch.Rect = .{ .x = 0, .y = 0, .w = @intCast(right), .h = @intCast(bottom) };
    if (bbox.w > budget.max_width) try out.diagnostics.append(arena, .width_overflow);
    const first = parts[0].sketch;
    return .{
        .bbox = bbox,
        .direction = direction,
        .nodes = try out.nodes.toOwnedSlice(arena),
        .clusters = &.{},
        .edges = try out.edges.toOwnedSlice(arena),
        .rails = try out.rails.toOwnedSlice(arena),
        .sharing = .{
            .realized = try out.realized(),
            .bundles = try out.bundles.toOwnedSlice(arena),
            .claims = try out.claims.toOwnedSlice(arena),
        },
        .edge_colours = first.edge_colours,
        .end_labels = first.end_labels,
        .end_side = first.end_side,
        .slots = try out.slots.toOwnedSlice(arena),
        .slots_omitted = out.slots_omitted,
        .diagnostics = try out.diagnostics.toOwnedSlice(arena),
        .budget = budget,
        .molecules = rects,
    };
}

const Joined = struct {
    arena: std.mem.Allocator,
    nodes: std.ArrayListUnmanaged(sketch.NodePlacement) = .empty,
    edges: std.ArrayListUnmanaged(sketch.EdgePath) = .empty,
    rails: std.ArrayListUnmanaged(sketch.Rail) = .empty,
    bundles: std.ArrayListUnmanaged(bundle_mod.Bundle) = .empty,
    claims: std.ArrayListUnmanaged(rail_star.RailClaim) = .empty,
    joins: std.ArrayListUnmanaged(stitch_sharing.PieceBundles) = .empty,
    fused: std.ArrayListUnmanaged([]const ledger.EdgeId) = .empty,
    slots: std.ArrayListUnmanaged(sketch.Slot) = .empty,
    slots_omitted: u32 = 0,
    diagnostics: std.ArrayListUnmanaged(sketch.Diagnostic) = .empty,

    fn add(self: *Joined, s: sketch.Sketch, dx: i32, dy: i32) error{OutOfMemory}!void {
        const a = self.arena;
        for (s.nodes) |p| {
            var moved = p;
            moved.rect.x += dx;
            moved.rect.y += dy;
            try self.nodes.append(a, moved);
        }
        for (s.edges) |e| {
            var moved = e;
            moved.polyline = try movedPoints(a, e.polyline, dx, dy);
            try self.edges.append(a, moved);
        }
        for (s.rails) |rail| {
            var moved = rail;
            moved.stem = try movedPoints(a, rail.stem, dx, dy);
            const taps = try a.dupe(sketch.Tap, rail.taps);
            for (taps) |*t| {
                t.at = .{ .x = t.at.x + dx, .y = t.at.y + dy };
                t.landing = .{ .x = t.landing.x + dx, .y = t.landing.y + dy };
            }
            moved.taps = taps;
            for (&moved.crossbar) |*p| p.* = .{ .x = p.x + dx, .y = p.y + dy };
            try self.rails.append(a, moved);
        }
        for (s.sharing.bundles) |b| try self.bundles.append(a, try stitch_sharing.moveSet(a, b, dx, dy));
        for (s.sharing.claims) |c| {
            var renamed = c;
            renamed.id = @intCast(self.claims.items.len + 1);
            try self.claims.append(a, renamed);
        }
        try self.joins.append(a, .{ .bundles = s.sharing.realized });
        try self.fused.appendSlice(a, s.sharing.realized.fused);
        for (s.slots) |sl| try self.slots.append(a, sl.moved(dx, dy));
        self.slots_omitted += s.slots_omitted;
        for (s.diagnostics) |d| if (d != .width_overflow) try self.diagnostics.append(a, d);
    }

    fn realized(self: *Joined) error{OutOfMemory}!ledger.RealizedBundles {
        var out = try stitch_sharing.merge(self.arena, self.joins.items);
        out.fused = try self.fused.toOwnedSlice(self.arena);
        return out;
    }
};

fn movedPoints(a: std.mem.Allocator, points: []const sketch.Point, dx: i32, dy: i32) error{OutOfMemory}![]sketch.Point {
    const out = try a.alloc(sketch.Point, points.len);
    for (points, out) |p, *o| o.* = .{ .x = p.x + dx, .y = p.y + dy };
    return out;
}

test {
    _ = @import("molecules_test.zig");
}
