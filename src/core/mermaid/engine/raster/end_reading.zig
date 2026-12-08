const std = @import("std");
const sketch = @import("../sketch.zig");

const Point = sketch.Point;

/// One drawn end of an edge whose ends read on the end side: its end run from the port, and the
/// cells along it, counted from the port, where a text beside it reads as that end's label.
pub const End = struct {
    port: Point,
    step: Point,
    first_host: i32,
    last_host: i32,
};

/// Every drawn end of every edge the Sketch gives an end side, on its routes and on its rails.
pub fn ends(a: std.mem.Allocator, s: sketch.Sketch) error{OutOfMemory}![]const End {
    if (s.end_side.len == 0) return &.{};
    var out: std.ArrayListUnmanaged(End) = .empty;
    errdefer out.deinit(a);
    for (s.edges) |ep| {
        const origin = ep.declaredId();
        if (!sided(s, origin) or ep.polyline.len < 2) continue;
        const total = sketch.inkLength(s, origin);
        const n = ep.polyline.len;
        try add(a, &out, s, ep.from, ep.polyline[0], runEnd(ep.polyline, false), ep.arrow_from != .none, total);
        try add(a, &out, s, ep.to, ep.polyline[n - 1], runEnd(ep.polyline, true), ep.arrow_to != .none, total);
    }
    for (s.rails) |rail| for (rail.taps) |tap| {
        const origin = tap.declaredId();
        if (!sided(s, origin) or rail.stem.len < 2) continue;
        const total = sketch.inkLength(s, origin);
        try add(a, &out, s, rail.pivot, rail.stem[0], runEnd(rail.stem, false), rail.pivot_arrow != .none, total);
        if (!tap.continues) try add(a, &out, s, tap.node, tap.landing, tap.at, tap.arrow != .none, total);
    };
    return out.toOwnedSlice(a);
}

fn sided(s: sketch.Sketch, origin: sketch.EdgeId) bool {
    return origin < s.end_side.len and s.end_side[origin];
}

/// The far point of the straight run that begins a polyline, from its last point with `reverse`.
fn runEnd(points: []const Point, reverse: bool) Point {
    const n = points.len;
    const at = if (reverse) points[n - 1] else points[0];
    var far = if (reverse) points[n - 2] else points[1];
    var k: usize = 2;
    while (k < n) : (k += 1) {
        const next = if (reverse) points[n - 1 - k] else points[k];
        if (!((at.x == far.x and far.x == next.x) or (at.y == far.y and far.y == next.y))) break;
        far = next;
    }
    return far;
}

fn add(a: std.mem.Allocator, out: *std.ArrayListUnmanaged(End), s: sketch.Sketch, node: sketch.NodeId, at: Point, toward: Point, decorated: bool, total: i32) error{OutOfMemory}!void {
    const np = sketch.placementById(s.nodes, node) orelse return;
    if (at.x != toward.x and at.y != toward.y) return;
    if (at.x == toward.x and at.y == toward.y) return;
    const step: Point = .{ .x = std.math.sign(toward.x - at.x), .y = std.math.sign(toward.y - at.y) };
    const port: Point = if (np.rect.contains(at)) at else .{ .x = at.x - step.x, .y = at.y - step.y };
    if (!np.rect.contains(port)) return;
    const run: i32 = @intCast(@abs(toward.x - port.x) + @abs(toward.y - port.y));
    try out.append(a, .{
        .port = port,
        .step = step,
        .first_host = 1 + @as(i32, @intFromBool(decorated)),
        .last_host = @min(run, @divTrunc(total - 1, 2)),
    });
}

/// Whether a text on `row` from `lx` across `cc` cells reads as the label of one of `all`: right
/// of a vertical end run or below a horizontal one, beside its host cells, or under a horizontal
/// tip with its first cell there at a left face and its last at a right face.
pub fn reads(all: []const End, lx: i32, row: i32, cc: i32) bool {
    for (all) |e| {
        if (e.step.x == 0) {
            const d = (row - e.port.y) * e.step.y;
            if (lx == e.port.x + 1 and d >= e.first_host and d <= e.last_host) return true;
            continue;
        }
        if (row != e.port.y + 1) continue;
        const near = e.port.x + e.step.x * e.first_host;
        const far = e.port.x + e.step.x * e.last_host;
        if (e.first_host <= e.last_host and lx <= @max(near, far) and lx + cc - 1 >= @min(near, far)) return true;
        const tip = e.port.x + e.step.x;
        if (if (e.step.x < 0) lx == tip else lx + cc - 1 == tip) return true;
    }
    return false;
}

test {
    _ = @import("end_reading_test.zig");
}
