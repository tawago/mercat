const std = @import("std");
const sketch = @import("sketch.zig");

pub fn deadSpace(allocator: std.mem.Allocator, s: sketch.Sketch, label_cells: []const sketch.Point) !u64 {
    const w: u64 = s.bbox.w;
    const h: u64 = s.bbox.h;
    const area = w * h;
    if (area == 0) return 0;
    var covered = try std.DynamicBitSet.initEmpty(allocator, @intCast(area));
    defer covered.deinit();
    for (s.clusters) |c| markRect(&covered, s.bbox, c.rect);
    for (s.nodes) |n| markRect(&covered, s.bbox, n.rect);
    for (s.edges) |e| {
        var legs = sketch.geom.runs(e.polyline);
        while (legs.next()) |run| markSegment(&covered, s.bbox, run);
    }
    for (s.rails) |rail| {
        var runs = rail.runs();
        while (runs.next()) |run| markSegment(&covered, s.bbox, run);
    }
    for (label_cells) |p| markCell(&covered, s.bbox, p.x, p.y);
    return area - covered.count();
}

fn markRect(covered: *std.DynamicBitSet, bbox: sketch.Rect, r: sketch.Rect) void {
    if (r.w == 0 or r.h == 0) return;
    const x0 = @max(r.x, bbox.x);
    const y0 = @max(r.y, bbox.y);
    const x1 = @min(r.right(), bbox.right());
    const y1 = @min(r.bottom(), bbox.bottom());
    var y = y0;
    while (y < y1) : (y += 1) {
        var x = x0;
        while (x < x1) : (x += 1) markCell(covered, bbox, x, y);
    }
}

fn markSegment(covered: *std.DynamicBitSet, bbox: sketch.Rect, run: [2]sketch.Point) void {
    var walk = sketch.geom.cells(run[0], run[1]);
    while (walk.next()) |c| markCell(covered, bbox, c.x, c.y);
}

fn markCell(covered: *std.DynamicBitSet, bbox: sketch.Rect, x: i32, y: i32) void {
    if (x < bbox.x or y < bbox.y or x >= bbox.right() or y >= bbox.bottom()) return;
    const col: u64 = @intCast(x - bbox.x);
    const row: u64 = @intCast(y - bbox.y);
    covered.set(@intCast(row * @as(u64, bbox.w) + col));
}

pub fn edgeStretch(s: sketch.Sketch) u64 {
    var total: u64 = 0;
    for (s.edges) |e| {
        if (e.polyline.len >= 2) total += stretch(e.polyline);
    }
    for (s.rails) |rail| total += stretch(rail.stem);
    return total;
}

fn stretch(points: []const sketch.Point) u64 {
    return @as(u64, @intCast(sketch.length(points))) -| @as(u64, @intCast(points[0].dist(points[points.len - 1])));
}

pub fn bends(s: sketch.Sketch) u64 {
    var total: u64 = 0;
    for (s.edges) |e| total += polylineBends(e.polyline);
    for (s.rails) |rail| {
        total += polylineBends(rail.stem);
        if (rail.crossbar[0].x != rail.crossbar[1].x) total += 1;
        for (rail.taps) |tap| total += @intFromBool(tap.at.x != rail.junction().x);
    }
    return total;
}

fn polylineBends(poly: []const sketch.Point) u64 {
    var total: u64 = 0;
    var prev: ?bool = null;
    var legs = sketch.geom.runs(poly);
    while (legs.next()) |leg| {
        if (leg[0].eql(leg[1])) continue;
        const vertical = leg[0].x == leg[1].x;
        total += @intFromBool(prev != null and prev.? != vertical);
        prev = vertical;
    }
    return total;
}

pub fn countCrossings(s: sketch.Sketch) u64 {
    var total: u64 = 0;
    for (s.edges, 0..) |ea, ai| for (s.edges[ai + 1 ..]) |eb| {
        total += crossingsBetween(ea.polyline, eb.polyline);
    };
    for (s.rails, 0..) |rail, ri| {
        var runs = rail.runs();
        while (runs.next()) |run| {
            for (s.edges) |e| total += crossingsBetween(&run, e.polyline);
            for (s.rails[ri + 1 ..]) |other| {
                var others = other.runs();
                while (others.next()) |far| total += crossingsBetween(&run, &far);
            }
        }
    }
    return total;
}

fn crossingsBetween(pa: []const sketch.Point, pb: []const sketch.Point) u64 {
    var total: u64 = 0;
    var as = sketch.geom.runs(pa);
    while (as.next()) |x| {
        var bs = sketch.geom.runs(pb);
        while (bs.next()) |y| total += @intFromBool(segmentsCross(x, y));
    }
    return total;
}

fn segmentsCross(a: [2]sketch.Point, b: [2]sketch.Point) bool {
    const h, const v = if (a[0].y == a[1].y) .{ a, b } else .{ b, a };
    if (h[0].y != h[1].y or h[0].x == h[1].x or v[0].x != v[1].x or v[0].y == v[1].y) return false;
    return v[0].x > @min(h[0].x, h[1].x) and v[0].x < @max(h[0].x, h[1].x) and h[0].y > @min(v[0].y, v[1].y) and h[0].y < @max(v[0].y, v[1].y);
}

pub fn labelWraps(s: sketch.Sketch) u64 {
    var n: u64 = 0;
    for (s.diagnostics) |d| switch (d) {
        .forced_label_wrap => n += 1,
        else => {},
    };
    return n;
}
