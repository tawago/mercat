const std = @import("std");
const sketch = @import("../sketch.zig");
const lattice = @import("../lattice.zig");
const colour_mod = @import("colour.zig");

const log = std.log.scoped(.mermaid_raster_clusters);

const Border = struct { role: lattice.BorderRole, arms: lattice.Neighbours };

const Span = struct {
    x0: u32,
    y0: u32,
    x1: u32,
    y1: u32,

    fn of(r: sketch.Rect, lat: *const lattice.Lattice) ?Span {
        if (r.w == 0 or r.h == 0 or r.x < 0 or r.y < 0 or r.right() > lat.width or r.bottom() > lat.height) return null;
        return .{ .x0 = @intCast(r.x), .y0 = @intCast(r.y), .x1 = @intCast(r.right() - 1), .y1 = @intCast(r.bottom() - 1) };
    }

    fn border(b: Span, x: u32, y: u32) ?Border {
        const top = y == b.y0;
        const bottom = y == b.y1;
        const left = x == b.x0;
        const right = x == b.x1;
        if (!(top or bottom or left or right)) return null;
        const flat = top or bottom;
        const side = left or right;
        return .{
            .role = if (top and left) .corner_nw else if (top and right) .corner_ne else if (bottom and left) .corner_sw else if (bottom and right) .corner_se else if (top) .edge_n else if (bottom) .edge_s else if (left) .edge_w else .edge_e,
            .arms = .{ .n = side and !top, .e = flat and !right, .s = side and !bottom, .w = flat and !left },
        };
    }
};

pub fn clusters(allocator: std.mem.Allocator, lat: *lattice.Lattice, s: sketch.Sketch) error{OutOfMemory}!void {
    const order = try allocator.alloc(u32, s.clusters.len);
    defer allocator.free(order);
    for (order, 0..) |*slot, i| slot.* = @intCast(i);
    std.mem.sort(u32, order, s.clusters, shallower);
    for (order) |i| if (!s.clusters[i].synthetic) boundary(lat, s.clusters[i]);
}

fn shallower(all: []const sketch.ClusterFrame, a: u32, b: u32) bool {
    return all[a].depth < all[b].depth;
}

fn boundary(lat: *lattice.Lattice, f: sketch.ClusterFrame) void {
    const r = f.rect;
    if (r.w < 2 or r.h < 2) return log.warn("cluster {d}: degenerate rect w={d} h={d}, skipped", .{ f.id, r.w, r.h });
    if (r.x < 0 or r.y < 0) return log.warn("cluster {d}: negative origin ({d},{d}), skipped", .{ f.id, r.x, r.y });
    const span = Span.of(r, lat) orelse return log.warn("cluster {d}: rect ({d},{d},{d}x{d}) exceeds lattice {d}x{d}, skipped", .{ f.id, r.x, r.y, r.w, r.h, lat.width, lat.height });
    var y = span.y0;
    while (y <= span.y1) : (y += 1) {
        var x = span.x0;
        while (x <= span.x1) : (x += 1) {
            const edge = span.border(x, y) orelse continue;
            const cell = lat.at(x, y);
            if (cell.occupant != .empty and cell.occupant != .cluster_border) continue;
            cell.* = .{ .occupant = .{ .cluster_border = .{ .cluster = f.id, .role = edge.role } }, .neighbours = edge.arms };
        }
    }
}

pub fn nodes(lat: *lattice.Lattice, s: sketch.Sketch) void {
    for (s.nodes) |np| {
        const span = Span.of(np.rect, lat) orelse continue;
        const colour = colour_mod.index(lat, np.outline);
        var y = span.y0;
        while (y <= span.y1) : (y += 1) {
            var x = span.x0;
            while (x <= span.x1) : (x += 1) {
                const cell = lat.at(x, y);
                if (cell.occupant != .empty) continue;
                cell.* = .{ .occupant = .{ .node_interior = np.id }, .neighbours = .{}, .shape = np.shape, .colour = colour };
                if (span.border(x, y)) |edge| wall(lat, x, y, np.id, edge.role, edge.arms);
            }
        }
        if (np.shape == .subroutine and np.rect.w >= 5 and np.rect.h >= 3) {
            for ([2]u32{ span.x0 + 1, span.x1 - 1 }, [2]lattice.BorderRole{ .edge_w, .edge_e }) |x, role| {
                arm(lat, x, span.y0, np.id, .{ .s = true });
                arm(lat, x, span.y1, np.id, .{ .n = true });
                y = span.y0 + 1;
                while (y < span.y1) : (y += 1) wall(lat, x, y, np.id, role, .{ .n = true, .s = true });
            }
        }
        if (np.rect.w >= 3) for (np.rules) |off| {
            if (off == 0 or off + 1 >= np.rect.h) continue;
            arm(lat, span.x0, span.y0 + off, np.id, .{ .e = true });
            arm(lat, span.x1, span.y0 + off, np.id, .{ .w = true });
            var x = span.x0 + 1;
            while (x < span.x1) : (x += 1) wall(lat, x, span.y0 + off, np.id, .rule, .{ .e = true, .w = true });
        };
    }
}

fn arm(lat: *lattice.Lattice, x: u32, y: u32, node: lattice.NodeId, extra: lattice.Neighbours) void {
    const cell = lat.at(x, y);
    if (cell.occupant == .node_border and cell.occupant.node_border.node == node) cell.neighbours = cell.neighbours.with(extra);
}

fn wall(lat: *lattice.Lattice, x: u32, y: u32, node: lattice.NodeId, role: lattice.BorderRole, arms: lattice.Neighbours) void {
    const cell = lat.at(x, y);
    if (cell.occupant != .node_interior or cell.occupant.node_interior != node) return;
    cell.occupant = .{ .node_border = .{ .node = node, .role = role } };
    cell.neighbours = arms;
}
