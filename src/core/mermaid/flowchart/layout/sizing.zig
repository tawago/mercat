const std = @import("std");
const prim = @import("prim");
const sg = @import("../sem_graph.zig");
const sketch = @import("../sketch.zig");
const sugiyama = @import("sugiyama.zig");
const node_geom = @import("node_geom.zig");
const ports = @import("ports.zig");
const rail_star = @import("../base/rail_star.zig");

const NodeGeom = node_geom.NodeGeom;

pub const FixedSize = struct { node: sg.NodeId, w: u32, h: u32, synthetic: bool = false };

/// The end of an edge that leaves this graph's frame: it takes a port of `node` on `side`, and
/// `extra` face cells more for its end label.
/// `edge` names the boundary-crossing edge and `end` says which of its ends stands at `node`.
pub const CrossingEnd = struct { node: sg.NodeId, side: sketch.Dir4, extra: u32 = 0, edge: sg.EdgeId, end: rail_star.Endpoint };

pub const Dims = struct { w: u32, h: u32 };

pub fn shapeMinDims(shape: sg.NodeShape) Dims {
    return switch (shape) {
        .circle, .double_circle => .{ .w = 5, .h = 3 },
        .cylinder => .{ .w = 5, .h = 3 },
        else => .{ .w = 3, .h = 3 },
    };
}

pub fn labelLines(
    a: std.mem.Allocator,
    label: []const u8,
    max_label_width: ?u32,
) error{OutOfMemory}![]const []const u8 {
    if (max_label_width) |cap| {
        return prim.wrapToWidth(a, label, cap);
    }
    var lines: std.ArrayListUnmanaged([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, label, prim.LINE_BREAK);
    while (it.next()) |seg| try lines.append(a, seg);
    return try lines.toOwnedSlice(a);
}

pub fn nodeLines(
    a: std.mem.Allocator,
    node: sg.Node,
    max_label_width: ?u32,
) error{OutOfMemory}![]const []const u8 {
    const starts = node.compartment_starts;
    if (starts.len == 0 and node.head_breaks == .anywhere) return labelLines(a, node.label, max_label_width);
    const head_end = if (starts.len == 0) std.math.maxInt(u32) else starts[0];
    var lines: std.ArrayListUnmanaged([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, node.label, prim.LINE_BREAK);
    var k: u32 = 0;
    while (it.next()) |seg| : (k += 1) {
        const cap = max_label_width orelse 0;
        if (k < head_end and cap != 0) {
            try prim.wrapAtSpaces(a, &lines, seg, cap);
        } else try lines.append(a, seg);
    }
    return try lines.toOwnedSlice(a);
}

pub fn headLines(node: sg.Node, lines: []const []const u8) u32 {
    const starts = node.compartment_starts;
    if (starts.len == 0) return 0;
    const features: u32 = @intCast(hardSegmentCount(node.label) - starts[0]);
    return @as(u32, @intCast(lines.len)) - features;
}

pub fn ruleOffsets(a: std.mem.Allocator, node: sg.Node, lines: []const []const u8, h: u32, flip: bool) error{OutOfMemory}![]const u32 {
    const starts = node.compartment_starts;
    if (starts.len == 0) return &.{};
    const head = headLines(node, lines);
    const out = try a.alloc(u32, starts.len);
    for (starts, out, 0..) |start, *r, j| {
        const down = 1 + head + (start - starts[0]) + @as(u32, @intCast(j));
        r.* = if (flip) h - 1 - down else down;
    }
    return out;
}

pub fn dimsFromLines(lines: []const []const u8, shape: sg.NodeShape, node_padding: u32) Dims {
    const min = shapeMinDims(shape);
    var widest: u32 = 0;
    for (lines) |line| {
        const w = prim.displayWidth(line);
        if (w > widest) widest = w;
    }
    const padded_w = widest + node_padding * 2 + 2;
    const w = if (padded_w > min.w) padded_w else min.w;
    const line_count: u32 = @intCast(if (lines.len == 0) 1 else lines.len);
    const h_text: u32 = line_count + 2;
    const h = if (h_text > min.h) h_text else min.h;
    return .{ .w = w, .h = h };
}

pub fn fixedSize(overrides: []const FixedSize, id: sg.NodeId) ?Dims {
    for (overrides) |f| {
        if (f.node == id) return .{ .w = f.w, .h = f.h };
    }
    return null;
}

pub fn realNode(graph: sg.SemGraph, id: sg.NodeId) sg.Node {
    for (graph.nodes) |n| {
        if (n.id == id) return n;
    }
    return graph.nodes[0];
}

pub fn sizeNodes(
    a: std.mem.Allocator,
    graph: sg.SemGraph,
    lg: sugiyama.LayeredGraph,
    geom: []NodeGeom,
    node_padding: u32,
    fixed_sizes: []const FixedSize,
    max_label_width: ?u32,
    node_lines: [][]const []const u8,
) error{OutOfMemory}!void {
    const swap = (graph.direction == .LR or graph.direction == .RL);
    for (lg.nodes, 0..) |n, i| {
        switch (n) {
            .real => |nid| {
                const node = realNode(graph, nid);
                const lines = try nodeLines(a, node, max_label_width);
                node_lines[i] = lines;
                const dims = fixedSize(fixed_sizes, nid) orelse ruled(dimsFromLines(lines, node.shape, node_padding), node);
                const w = if (swap) dims.h else dims.w;
                const h = if (swap) dims.w else dims.h;
                geom[i] = .{ .x = 0, .y = 0, .w = w, .h = h, .layer = 0 };
            },
            .virtual => {
                node_lines[i] = &.{};
                geom[i] = .{ .x = 0, .y = 0, .w = 1, .h = 1, .layer = 0 };
            },
        }
    }
    for (lg.layers, 0..) |row, layer| {
        for (row) |idx| geom[idx].layer = @intCast(layer);
    }
}

fn ruled(dims: Dims, node: sg.Node) Dims {
    return .{ .w = dims.w, .h = dims.h + @as(u32, @intCast(node.compartment_starts.len)) };
}

pub fn forcedWraps(
    a: std.mem.Allocator,
    graph: sg.SemGraph,
    lg: sugiyama.LayeredGraph,
    node_lines: []const []const []const u8,
) error{OutOfMemory}![]const sketch.Diagnostic {
    var out: std.ArrayListUnmanaged(sketch.Diagnostic) = .empty;
    for (lg.nodes, node_lines) |ln, lines| {
        const nid = switch (ln) {
            .real => |id| id,
            .virtual => continue,
        };
        if (lines.len > hardSegmentCount(realNode(graph, nid).label)) {
            try out.append(a, .{ .forced_label_wrap = .{ .node = nid } });
        }
    }
    return try out.toOwnedSlice(a);
}

fn hardSegmentCount(label: []const u8) usize {
    var n: usize = 1;
    for (label) |c| {
        if (c == prim.LINE_BREAK) n += 1;
    }
    return n;
}

/// Each node grows to give every line at a face a port of its own. In a graph with no sharing by
/// place the ends of edges that leave the graph's frame count too.
pub fn applyPortDemand(graph: sg.SemGraph, lg: sugiyama.LayeredGraph, geom: []NodeGeom, derived: []const ports.DerivedAttachment, crossing_ends: []const CrossingEnd) void {
    const swap = graph.direction == .LR or graph.direction == .RL;
    for (lg.nodes, 0..) |node, i| switch (node) {
        .virtual => {},
        .real => |id| {
            var demand = ports.sideDemand(derived, id);
            var extra: ports.SideDemand = .{};
            if (!graph.sharing_by_place) for (crossing_ends) |end| {
                if (end.node != id) continue;
                switch (end.side) {
                    inline else => |side| {
                        @field(demand, @tagName(side)) += 1;
                        @field(extra, @tagName(side)) += end.extra;
                    },
                }
            };
            const min = ports.demandDims(demand);
            const rules: u32 = if (@max(demand.east, demand.west) > 0) @intCast(realNode(graph, id).compartment_starts.len) else 0;
            const across = min.w_min + @max(extra.north, extra.south);
            const along = min.h_min + rules + @max(extra.east, extra.west);
            const want_w = if (swap) along else across;
            const want_h = if (swap) across else along;
            geom[i].w = @max(geom[i].w, want_w);
            geom[i].h = @max(geom[i].h, want_h);
        },
    };
}

pub fn buildPlacements(
    a: std.mem.Allocator,
    graph: sg.SemGraph,
    lg: sugiyama.LayeredGraph,
    geom: []const NodeGeom,
    node_lines: []const []const []const u8,
    flip_rules: bool,
) error{OutOfMemory}![]sketch.NodePlacement {
    var out: std.ArrayListUnmanaged(sketch.NodePlacement) = .empty;
    for (lg.nodes, 0..) |ln, i| {
        switch (ln) {
            .real => |nid| {
                const node = realNode(graph, nid);
                const g = geom[i];
                try out.append(a, .{
                    .id = nid,
                    .rect = .{ .x = g.x, .y = g.y, .w = g.w, .h = g.h },
                    .shape = mapShape(node.shape),
                    .lines = node_lines[i],
                    .cluster_id = null,
                    .outline = node.outline,
                    .head_lines = headLines(node, node_lines[i]),
                    .rules = try ruleOffsets(a, node, node_lines[i], g.h, flip_rules),
                });
            },
            .virtual => {},
        }
    }
    return try out.toOwnedSlice(a);
}

fn mapShape(s: sg.NodeShape) sketch.Shape {
    return switch (s) {
        .rect => .rect,
        .round => .round,
        .stadium => .stadium,
        .subroutine => .subroutine,
        .cylinder => .cylinder,
        .circle, .double_circle => .circle,
        .asymmetric_right => .asymmetric_right,
        .rhombus => .rhombus,
        .hexagon => .hexagon,
        .parallelogram, .parallelogram_alt => .parallelogram,
        .trapezoid, .trapezoid_alt => .trapezoid,
    };
}

test {
    _ = @import("sizing_test.zig");
}
