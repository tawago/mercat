const sg = @import("../sem_graph.zig");
const sketch = @import("../sketch.zig");
const lanes = @import("../base/lanes.zig");

pub const LaneClaim = lanes.LaneClaim;
pub const assign = lanes.assign;

pub fn runClear(
    horizontal: bool,
    c: i32,
    lo: i32,
    hi: i32,
    placements: []const sketch.NodePlacement,
    from_id: sg.NodeId,
    to_id: sg.NodeId,
    pad: i32,
) bool {
    const grow = pad + 1;
    for (placements) |p| {
        if (p.id == from_id or p.id == to_id) continue;
        const r = p.rect;
        const inflated: sketch.Rect = if (horizontal)
            .{ .x = r.x, .y = r.y - grow, .w = r.w, .h = @intCast(@as(i32, @intCast(r.h)) + 2 * grow) }
        else
            .{ .x = r.x - grow, .y = r.y, .w = @intCast(@as(i32, @intCast(r.w)) + 2 * grow), .h = r.h };
        if (inflated.lineIntrudes(horizontal, c, lo, hi)) return false;
    }
    return true;
}

pub fn clearRunBase(
    horizontal: bool,
    placements: []const sketch.NodePlacement,
    from_id: sg.NodeId,
    to_id: sg.NodeId,
    pad: i32,
) ?i32 {
    const s = (sketch.placementById(placements, from_id) orelse return null).rect;
    const d = (sketch.placementById(placements, to_id) orelse return null).rect;
    const sc = s.center();
    const dc = d.center();
    const lo = if (horizontal) @min(sc.x, dc.x) else @min(sc.y, dc.y);
    const hi = if (horizontal) @max(sc.x, dc.x) else @max(sc.y, dc.y);
    const start = (if (horizontal) @max(s.bottom(), d.bottom()) else @max(s.right(), d.right())) + pad;
    var c = start;
    while (c < start + 4096) : (c += 1) {
        if (runClear(horizontal, c, lo, hi, placements, from_id, to_id, pad)) return c;
    }
    return start;
}

test {
    _ = @import("lanes_test.zig");
}
