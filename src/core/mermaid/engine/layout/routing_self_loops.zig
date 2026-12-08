const std = @import("std");
const sg = @import("../sem_graph.zig");
const sketch = @import("../sketch.zig");
const sketch_clearance = @import("../sketch_clearance.zig");

pub const SelfLoop = struct {
    polyline: []sketch.Point,
    port_from: sketch.Port,
    port_to: sketch.Port,
};

const OFF_H: i32 = 4;
const OFF_V: i32 = 3;

pub fn selfLoop(
    a: std.mem.Allocator,
    dir: sg.Direction,
    node_p: sketch.NodePlacement,
    placements: []const sketch.NodePlacement,
) error{OutOfMemory}!SelfLoop {
    switch (dir) {
        .TD, .BT => {
            if (!topLoopBlocked(node_p, placements)) return try topLoop(a, node_p);
            if (try belowEastLoop(a, node_p, placements)) |sl| return sl;
            return try topLoop(a, node_p);
        },
        .LR, .RL => return try southLoop(a, node_p),
    }
}

pub fn mirrored(a: std.mem.Allocator, dir: sg.Direction, node_p: sketch.NodePlacement, sl: SelfLoop) error{OutOfMemory}!SelfLoop {
    const r = node_p.rect;
    const poly = try a.dupe(sketch.Point, sl.polyline);
    for (poly) |*pt| switch (dir) {
        .TD, .BT => pt.x = 2 * r.x + @as(i32, @intCast(r.w)) - 1 - pt.x,
        .LR, .RL => pt.y = 2 * r.y + @as(i32, @intCast(r.h)) - 1 - pt.y,
    };
    return .{ .polyline = poly, .port_from = mirrorPort(dir, sl.port_from), .port_to = mirrorPort(dir, sl.port_to) };
}

fn mirrorPort(dir: sg.Direction, port: sketch.Port) sketch.Port {
    var out = port;
    out.side = switch (dir) {
        .TD, .BT => switch (port.side) {
            .east => .west,
            .west => .east,
            else => port.side,
        },
        .LR, .RL => switch (port.side) {
            .south => .north,
            .north => .south,
            else => port.side,
        },
    };
    return out;
}

const LIFT_REACH: i32 = 4;
const OVERSHOOT_REACH: i32 = OFF_H + 2;

/// How much further than its usual reach a loop may grow, across and up.
pub const Growth = struct { across: i32 = 0, up: i32 = 0 };

/// What a loop must grow by so each end label's slot fits on its end run: a horizontal end run
/// holds its stretch and a vertical one turns past the clearing, the far leg clear of the text.
pub fn growthFor(slots: []const sketch.Slot, edge: sg.EdgeId, node_p: sketch.NodePlacement) Growth {
    var g: Growth = .{};
    for (slots) |s| {
        if (s.edge != edge) continue;
        const past: i32 = @intCast(s.last_host + 2);
        if (s.vertical()) {
            g.up = @max(g.up, past);
            g.across = @max(g.across, s.last + 2 - (node_p.rect.right() - 1));
        } else g.across = @max(g.across, past);
    }
    return g;
}

/// True when a loop rises above the top row and reaches the last column the width allows.
pub fn cutByWidth(polyline: []const sketch.Point, top: i32, max_width: u32) bool {
    var above = false;
    var cut = false;
    for (polyline) |pt| {
        above = above or pt.y < top;
        cut = cut or pt.x >= @as(i32, @intCast(max_width)) - 1;
    }
    return above and cut;
}

/// True when another box stands inside the span a loop encloses.
pub fn passesRound(polyline: []const sketch.Point, placements: []const sketch.NodePlacement, node: sg.NodeId) bool {
    if (polyline.len == 0) return false;
    var lo = polyline[0];
    var hi = polyline[0];
    for (polyline) |pt| {
        lo = .{ .x = @min(lo.x, pt.x), .y = @min(lo.y, pt.y) };
        hi = .{ .x = @max(hi.x, pt.x), .y = @max(hi.y, pt.y) };
    }
    const span: sketch.Rect = .{ .x = lo.x, .y = lo.y, .w = @intCast(hi.x - lo.x + 1), .h = @intCast(hi.y - lo.y + 1) };
    for (placements) |p| if (p.id != node and span.overlaps(p.rect)) return true;
    return false;
}

pub fn grows(g: Growth) bool {
    return g.across != 0 or g.up != 0;
}

/// True when a loop rises above the top row and reaches past the last column the width allows.
pub fn pastWidth(polyline: []const sketch.Point, top: i32, max_width: u32) bool {
    return cutByWidth(polyline, top, max_width + 1);
}

pub fn topRow(placements: []const sketch.NodePlacement) i32 {
    var top: i32 = if (placements.len == 0) 0 else placements[0].rect.y;
    for (placements) |p| top = @min(top, p.rect.y);
    return top;
}

pub fn loopCandidate(
    a: std.mem.Allocator,
    dir: sg.Direction,
    node_p: sketch.NodePlacement,
    port_from: sketch.Port,
    port_to: sketch.Port,
    step: u32,
    unshared: bool,
    growth: Growth,
) error{OutOfMemory}!?SelfLoop {
    const r = node_p.rect;
    const k: i32 = @intCast(step);
    const lift_reach = LIFT_REACH + growth.up;
    if (dir == .TD or dir == .BT) {
        const per_lift = OVERSHOOT_REACH + growth.across;
        if (k >= per_lift * (lift_reach + 2)) return null;
        const rung = @divTrunc(k, per_lift);
        const lift = if (rung <= lift_reach) OFF_V + rung else OFF_V - 1;
        const overshoot = 1 + @rem(k + @as(i32, if (unshared) OFF_H - 1 else 0), per_lift);
        if (r.y < lift and !unshared) return null;
        const east_y = r.y + @as(i32, @intCast(port_from.offset));
        const north_x = r.x + @as(i32, @intCast(port_to.offset));
        const loop_x = r.right() - 1 + overshoot;
        const loop_y = r.y - lift;
        const poly = try a.alloc(sketch.Point, 5);
        @memcpy(poly, &[_]sketch.Point{
            .{ .x = r.right() - 1, .y = east_y }, .{ .x = loop_x, .y = east_y },
            .{ .x = loop_x, .y = loop_y },        .{ .x = north_x, .y = loop_y },
            .{ .x = north_x, .y = r.y },
        });
        return .{ .polyline = poly, .port_from = port_from, .port_to = port_to };
    }
    if (k > lift_reach) return null;
    const exit_x = r.x + @as(i32, @intCast(port_from.offset));
    const enter_x = r.x + @as(i32, @intCast(port_to.offset));
    const south_y = r.bottom() - 1;
    const loop_y = south_y + OFF_V + k;
    const poly = try a.alloc(sketch.Point, 4);
    @memcpy(poly, &[_]sketch.Point{
        .{ .x = exit_x, .y = south_y }, .{ .x = exit_x, .y = loop_y },
        .{ .x = enter_x, .y = loop_y }, .{ .x = enter_x, .y = south_y },
    });
    return .{ .polyline = poly, .port_from = port_from, .port_to = port_to };
}

const TopGeom = struct { east_x: i32, east_y: i32, north_x: i32, north_y: i32, loop_x: i32, loop_y: i32 };

fn eastOffset(node_p: sketch.NodePlacement) u32 {
    return node_p.offRule(.east, node_p.rect.h / 2);
}

fn topLoopGeom(node_p: sketch.NodePlacement) TopGeom {
    const r = node_p.rect;
    const w_i: i32 = @intCast(r.w);
    return .{
        .east_x = r.right() - 1,
        .east_y = r.y + @as(i32, @intCast(eastOffset(node_p))),
        .north_x = r.x + @divTrunc(w_i, 2),
        .north_y = r.y,
        .loop_x = r.right() - 1 + OFF_H,
        .loop_y = r.y - OFF_V,
    };
}

fn topLoop(a: std.mem.Allocator, node_p: sketch.NodePlacement) error{OutOfMemory}!SelfLoop {
    const r = node_p.rect;
    const g = topLoopGeom(node_p);
    var poly: std.ArrayListUnmanaged(sketch.Point) = .empty;
    try poly.append(a, .{ .x = g.east_x, .y = g.east_y });
    try poly.append(a, .{ .x = g.loop_x, .y = g.east_y });
    try poly.append(a, .{ .x = g.loop_x, .y = g.loop_y });
    try poly.append(a, .{ .x = g.north_x, .y = g.loop_y });
    try poly.append(a, .{ .x = g.north_x, .y = g.north_y });
    return .{
        .polyline = try poly.toOwnedSlice(a),
        .port_from = .{ .node = node_p.id, .side = .east, .offset = eastOffset(node_p) },
        .port_to = .{ .node = node_p.id, .side = .north, .offset = @divTrunc(r.w, 2) },
    };
}

fn topLoopBlocked(node_p: sketch.NodePlacement, placements: []const sketch.NodePlacement) bool {
    const g = topLoopGeom(node_p);
    const id = node_p.id;
    if (sketch_clearance.rowTouchesAny(g.east_y, g.east_x + 1, g.loop_x, placements, id, id)) return true;
    if (sketch_clearance.columnTouchesAny(g.loop_x, g.loop_y, g.east_y, placements, id, id)) return true;
    if (sketch_clearance.rowTouchesAny(g.loop_y, g.north_x, g.loop_x, placements, id, id)) return true;
    if (sketch_clearance.columnTouchesAny(g.north_x, g.loop_y, g.north_y - 1, placements, id, id)) return true;
    return false;
}

fn belowEastLoop(
    a: std.mem.Allocator,
    node_p: sketch.NodePlacement,
    placements: []const sketch.NodePlacement,
) error{OutOfMemory}!?SelfLoop {
    const r = node_p.rect;
    const w_i: i32 = @intCast(r.w);
    const id = node_p.id;
    const k = selfLoopHalfGap(r.w);
    const exit_x = r.x + @divTrunc(w_i, 2) + k;
    const south_y = r.bottom() - 1;
    const east_x = r.right() - 1;
    const east_y = r.y + @as(i32, @intCast(eastOffset(node_p)));

    var gap_y = south_y + 1;
    while (gap_y <= south_y + 3) : (gap_y += 1) {
        if (sketch_clearance.columnTouchesAny(exit_x, south_y + 1, gap_y, placements, id, id)) return null;
        var arm_x = east_x + 3;
        while (arm_x <= east_x + OFF_H + 3) : (arm_x += 1) {
            if (sketch_clearance.rowTouchesAny(gap_y, exit_x, arm_x, placements, id, id)) continue;
            if (sketch_clearance.columnTouchesAny(arm_x, east_y, gap_y, placements, id, id)) continue;
            if (sketch_clearance.rowTouchesAny(east_y, east_x + 1, arm_x, placements, id, id)) continue;

            var poly: std.ArrayListUnmanaged(sketch.Point) = .empty;
            try poly.append(a, .{ .x = exit_x, .y = south_y });
            try poly.append(a, .{ .x = exit_x, .y = gap_y });
            try poly.append(a, .{ .x = arm_x, .y = gap_y });
            try poly.append(a, .{ .x = arm_x, .y = east_y });
            try poly.append(a, .{ .x = east_x, .y = east_y });
            return .{
                .polyline = try poly.toOwnedSlice(a),
                .port_from = .{ .node = id, .side = .south, .offset = @intCast(exit_x - r.x) },
                .port_to = .{ .node = id, .side = .east, .offset = eastOffset(node_p) },
            };
        }
    }
    return null;
}

fn southLoop(a: std.mem.Allocator, node_p: sketch.NodePlacement) error{OutOfMemory}!SelfLoop {
    const r = node_p.rect;
    const w_i: i32 = @intCast(r.w);
    const k = selfLoopHalfGap(r.w);
    const exit_x = r.x + @divTrunc(w_i, 2) - k;
    const enter_x = r.x + @divTrunc(w_i, 2) + k;
    const south_y = r.bottom() - 1;
    const loop_y = south_y + OFF_V;
    var poly: std.ArrayListUnmanaged(sketch.Point) = .empty;
    try poly.append(a, .{ .x = exit_x, .y = south_y });
    try poly.append(a, .{ .x = exit_x, .y = loop_y });
    try poly.append(a, .{ .x = enter_x, .y = loop_y });
    try poly.append(a, .{ .x = enter_x, .y = south_y });
    return .{
        .polyline = try poly.toOwnedSlice(a),
        .port_from = .{ .node = node_p.id, .side = .south, .offset = @intCast(exit_x - r.x) },
        .port_to = .{ .node = node_p.id, .side = .south, .offset = @intCast(enter_x - r.x) },
    };
}

pub fn selfLoopHalfGap(w: u32) i32 {
    const w_i: i32 = @intCast(w);
    const half = @divTrunc(w_i, 2);
    const max_k = @min(half - 1, w_i - 2 - half);
    if (max_k < 1) return 1;
    const want = @divTrunc(w_i, 4);
    return std.math.clamp(want, 1, max_k);
}

test {
    _ = @import("routing_self_loops_test.zig");
}
