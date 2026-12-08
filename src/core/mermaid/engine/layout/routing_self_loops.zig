const std = @import("std");
const sg = @import("../sem_graph.zig");
const sketch = @import("../sketch.zig");
const sketch_clearance = @import("../sketch_clearance.zig");

const Point = sketch.Point;
const rowTouches = sketch_clearance.rowTouchesAny;
const columnTouches = sketch_clearance.columnTouchesAny;

pub const SelfLoop = struct {
    polyline: []Point,
    port_from: sketch.Port,
    port_to: sketch.Port,
};

const OFF_H: i32 = 4;
const OFF_V: i32 = 3;
const LIFT_REACH: i32 = 4;
const OVERSHOOT_REACH: i32 = OFF_H + 2;

pub fn selfLoop(a: std.mem.Allocator, dir: sg.Direction, node_p: sketch.NodePlacement, placements: []const sketch.NodePlacement) error{OutOfMemory}!SelfLoop {
    const r = node_p.rect;
    const id = node_p.id;
    const mid: i32 = @intCast(r.w / 2);
    const east: sketch.Port = .{ .node = id, .side = .east, .offset = node_p.offRule(.east, r.h / 2) };
    if (dir == .LR or dir == .RL) {
        const k = selfLoopHalfGap(r.w);
        return (try loopCandidate(a, dir, node_p, .{ .node = id, .side = .south, .offset = @intCast(mid - k) }, .{ .node = id, .side = .south, .offset = @intCast(mid + k) }, 0, false, .{})).?;
    }
    const top = (try loopCandidate(a, dir, node_p, east, .{ .node = id, .side = .north, .offset = r.w / 2 }, 0, true, .{})).?;
    const p = top.polyline;
    const blocked = rowTouches(p[0].y, p[0].x + 1, p[1].x, placements, id, id) or columnTouches(p[1].x, p[2].y, p[0].y, placements, id, id) or
        rowTouches(p[2].y, p[3].x, p[1].x, placements, id, id) or columnTouches(p[3].x, p[2].y, p[4].y - 1, placements, id, id);
    if (!blocked) return top;
    return try belowEastLoop(a, node_p, east, placements) orelse top;
}

pub fn mirrored(a: std.mem.Allocator, dir: sg.Direction, node_p: sketch.NodePlacement, sl: SelfLoop) error{OutOfMemory}!SelfLoop {
    const m = sketch.Motion.flip(dir == .TD or dir == .BT, node_p.rect);
    var out: SelfLoop = .{ .polyline = try m.points(a, sl.polyline), .port_from = sl.port_from, .port_to = sl.port_to };
    out.port_from.side = m.side(sl.port_from.side);
    out.port_to.side = m.side(sl.port_to.side);
    return out;
}

pub const Growth = struct {
    across: i32 = 0,
    up: i32 = 0,

    pub fn any(g: Growth) bool {
        return g.across != 0 or g.up != 0;
    }
};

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

pub fn cutByWidth(polyline: []const Point, top: i32, max_width: u32) bool {
    var above = false;
    var cut = false;
    for (polyline) |pt| {
        above = above or pt.y < top;
        cut = cut or pt.x >= @as(i32, @intCast(max_width)) - 1;
    }
    return above and cut;
}

pub fn passesRound(polyline: []const Point, placements: []const sketch.NodePlacement, node: sg.NodeId) bool {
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

pub fn topRow(placements: []const sketch.NodePlacement) i32 {
    var top: i32 = if (placements.len == 0) 0 else placements[0].rect.y;
    for (placements) |p| top = @min(top, p.rect.y);
    return top;
}

pub fn loopCandidate(a: std.mem.Allocator, dir: sg.Direction, node_p: sketch.NodePlacement, port_from: sketch.Port, port_to: sketch.Port, step: u32, unshared: bool, growth: Growth) error{OutOfMemory}!?SelfLoop {
    const r = node_p.rect;
    const k: i32 = @intCast(step);
    const lift_reach = LIFT_REACH + growth.up;
    const from_at = r.x + @as(i32, @intCast(port_from.offset));
    const to_x = r.x + @as(i32, @intCast(port_to.offset));
    const south_y = r.bottom() - 1;
    if (dir == .TD or dir == .BT) {
        const per_lift = OVERSHOOT_REACH + growth.across;
        if (k >= per_lift * (lift_reach + 2)) return null;
        const rung = @divTrunc(k, per_lift);
        const lift = if (rung <= lift_reach) OFF_V + rung else OFF_V - 1;
        if (r.y < lift and !unshared) return null;
        const east_y = r.y + @as(i32, @intCast(port_from.offset));
        const loop_x = r.right() + @rem(k + @as(i32, if (unshared) OFF_H - 1 else 0), per_lift);
        const poly = [_]Point{ .{ .x = r.right() - 1, .y = east_y }, .{ .x = loop_x, .y = east_y }, .{ .x = loop_x, .y = r.y - lift }, .{ .x = to_x, .y = r.y - lift }, .{ .x = to_x, .y = r.y } };
        return .{ .polyline = try a.dupe(Point, &poly), .port_from = port_from, .port_to = port_to };
    }
    if (k > lift_reach) return null;
    const loop_y = south_y + OFF_V + k;
    const poly = [_]Point{ .{ .x = from_at, .y = south_y }, .{ .x = from_at, .y = loop_y }, .{ .x = to_x, .y = loop_y }, .{ .x = to_x, .y = south_y } };
    return .{ .polyline = try a.dupe(Point, &poly), .port_from = port_from, .port_to = port_to };
}

fn belowEastLoop(a: std.mem.Allocator, node_p: sketch.NodePlacement, east: sketch.Port, placements: []const sketch.NodePlacement) error{OutOfMemory}!?SelfLoop {
    const r = node_p.rect;
    const id = node_p.id;
    const exit_x = r.x + @divTrunc(@as(i32, @intCast(r.w)), 2) + selfLoopHalfGap(r.w);
    const south_y = r.bottom() - 1;
    const east_x = r.right() - 1;
    const east_y = r.y + @as(i32, @intCast(east.offset));
    var gap_y = south_y + 1;
    while (gap_y <= south_y + 3) : (gap_y += 1) {
        if (columnTouches(exit_x, south_y + 1, gap_y, placements, id, id)) return null;
        var arm_x = east_x + 3;
        while (arm_x <= east_x + OFF_H + 3) : (arm_x += 1) {
            if (rowTouches(gap_y, exit_x, arm_x, placements, id, id) or columnTouches(arm_x, east_y, gap_y, placements, id, id) or rowTouches(east_y, east_x + 1, arm_x, placements, id, id)) continue;
            const poly = [_]Point{ .{ .x = exit_x, .y = south_y }, .{ .x = exit_x, .y = gap_y }, .{ .x = arm_x, .y = gap_y }, .{ .x = arm_x, .y = east_y }, .{ .x = east_x, .y = east_y } };
            return .{ .polyline = try a.dupe(Point, &poly), .port_from = .{ .node = id, .side = .south, .offset = @intCast(exit_x - r.x) }, .port_to = east };
        }
    }
    return null;
}

pub fn selfLoopHalfGap(w: u32) i32 {
    const w_i: i32 = @intCast(w);
    const half = @divTrunc(w_i, 2);
    const max_k = @min(half - 1, w_i - 2 - half);
    if (max_k < 1) return 1;
    return std.math.clamp(@divTrunc(w_i, 4), 1, max_k);
}
