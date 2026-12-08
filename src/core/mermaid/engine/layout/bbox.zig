const prim = @import("prim");
const sketch = @import("../sketch.zig");
const fan_rail = @import("fan_rail.zig");

const Extent = struct {
    min_x: i32,
    min_y: i32,
    max_x: i32,
    max_y: i32,

    fn span(e: *Extent, x: i32, y: i32, right: i32, below: i32) void {
        e.min_x = @min(e.min_x, x);
        e.min_y = @min(e.min_y, y);
        e.max_x = @max(e.max_x, right);
        e.max_y = @max(e.max_y, below);
    }

    fn point(e: *Extent, pt: sketch.Point) void {
        e.span(pt.x, pt.y, pt.x + 1, pt.y + 1);
    }

    fn label(e: *Extent, fp: LabelFootprint) void {
        e.span(fp.lx, fp.ly, fp.lend_x, fp.ly + 1);
    }
};

pub fn computeBbox(placements: []sketch.NodePlacement, edges: []sketch.EdgePath, end_labels: []const prim.EndLabels, polylines: [][]sketch.Point, rails: []fan_rail.Built, slots: []sketch.Slot, pressure: bool, max_width: u32) sketch.Rect {
    if (placements.len == 0) return .{ .x = 0, .y = 0, .w = 0, .h = 0 };
    const first = placements[0].rect;
    var e: Extent = .{ .min_x = first.x, .min_y = first.y, .max_x = first.right(), .max_y = first.bottom() };
    for (placements) |p| e.span(p.rect.x, p.rect.y, p.rect.right(), p.rect.bottom());
    for (edges) |edge| {
        for (edge.polyline) |pt| e.point(pt);
        endLabelReach(placements, edge, end_labels, slots, e.min_x, max_width, &e.max_x, &e.max_y);
        if (pressure and edge.role == .back_edge) continue;
        if (labelFootprint(edge, false, max_width, 0)) |fp| e.label(fp);
    }
    for (slots) |sl| {
        e.min_y = @min(e.min_y, sl.row);
        e.max_y = @max(e.max_y, sl.row + 1);
        e.max_x = @max(e.max_x, @min(sl.last + 1, e.min_x + @as(i32, @intCast(max_width))));
    }
    for (rails) |b| {
        const rail = b.rail;
        for (rail.stem) |pt| e.point(pt);
        for (rail.crossbar) |pt| e.point(pt);
        for (rail.taps) |tap| {
            e.point(tap.at);
            e.point(tap.landing);
            const lbl = tap.label orelse continue;
            if (lbl.len == 0) continue;
            const seg = rail.tapLabelSeg(tap);
            const lbl_w = prim.displayWidth(lbl);
            const anchor = prim.edgeLabelAnchor(seg[0].x, seg[0].y, seg[1].x, seg[1].y, lbl_w, .{});
            e.span(anchor.x, anchor.y, anchor.x + @as(i32, @intCast(lbl_w)), anchor.y + 1);
        }
    }
    for (edges) |*edge| {
        if (!(pressure and edge.role == .back_edge)) continue;
        const fp = labelFootprint(edge.*, true, max_width, e.max_x) orelse continue;
        edge.label_left_of_run = fp.left_of_run;
        e.label(fp);
    }
    if (e.min_x != 0 or e.min_y != 0) {
        const m: sketch.Motion = .{ .dx = -e.min_x, .dy = -e.min_y };
        for (placements) |*p| p.rect = m.rect(p.rect);
        for (polylines) |pts| for (pts) |*pt| {
            pt.* = m.point(pt.*);
        };
        for (rails) |*b| {
            for (&b.rail.crossbar) |*pt| pt.* = m.point(pt.*);
            for (b.taps) |*tap| {
                tap.at = m.point(tap.at);
                tap.landing = m.point(tap.landing);
            }
        }
        for (slots) |*sl| sl.* = sl.moved(m);
    }
    return .{ .x = 0, .y = 0, .w = @intCast(e.max_x - e.min_x), .h = @intCast(e.max_y - e.min_y) };
}

fn endLabelReach(placements: []const sketch.NodePlacement, e: sketch.EdgePath, end_labels: []const prim.EndLabels, slots: []const sketch.Slot, min_x: i32, max_width: u32, max_x: *i32, max_y: *i32) void {
    if (e.origin >= end_labels.len or e.polyline.len < 2 or e.from == e.to) return;
    const pts = e.polyline;
    labels: for (end_labels[e.origin], 0..) |maybe, k| {
        const el = maybe orelse continue;
        for (slots) |sl| if (sl.edge == e.origin and sl.end == k) continue :labels;
        if (el.node != e.from and el.node != e.to) continue;
        const np = sketch.placementById(placements, el.node) orelse continue;
        const first = gap(np.rect, pts[0]) <= gap(np.rect, pts[pts.len - 1]);
        const at = if (first) pts[0] else pts[pts.len - 1];
        const toward = if (first) pts[1] else pts[pts.len - 2];
        if (at.x == toward.x) {
            const reach = at.x + 1 + @as(i32, @intCast(prim.displayWidth(el.text)));
            if (reach - min_x <= @as(i64, max_width)) max_x.* = @max(max_x.*, reach);
        } else max_y.* = @max(max_y.*, at.y + 2);
    }
}

fn gap(r: sketch.Rect, p: sketch.Point) i32 {
    return @max(@max(r.x - p.x, p.x - (r.right() - 1), 0), @max(r.y - p.y, p.y - (r.bottom() - 1), 0));
}

const LabelFootprint = struct { lx: i32, ly: i32, lend_x: i32, left_of_run: bool };

fn labelFootprint(e: sketch.EdgePath, back_ctx: bool, max_width: u32, others_right: i32) ?LabelFootprint {
    const lbl = e.label orelse return null;
    if (lbl.len == 0 or e.polyline.len < 2) return null;
    const seg = midSegment(e.polyline) orelse return null;
    const a = seg[0];
    const b = seg[1];
    const lbl_w = prim.displayWidth(lbl);
    const anchor = prim.edgeLabelAnchor(a.x, a.y, b.x, b.y, lbl_w, if (back_ctx) .{ .active = true, .max_width = max_width, .others_right = others_right } else .{});
    const roomed = !back_ctx and a.x == b.x and @abs(b.y - a.y) >= 4;
    const lx = if (roomed) a.x - @divTrunc(@as(i32, @intCast(lbl_w)) - 1, 2) else anchor.x;
    return .{ .lx = lx, .ly = anchor.y, .lend_x = lx + @as(i32, @intCast(lbl_w)), .left_of_run = anchor.x < @divTrunc(a.x + b.x, 2) + 2 };
}

fn midSegment(poly: []const sketch.Point) ?[2]sketch.Point {
    var count: usize = 0;
    var legs = sketch.geom.runs(poly);
    while (legs.next()) |leg| count += @intFromBool(!leg[0].eql(leg[1]));
    legs = sketch.geom.runs(poly);
    var seen: usize = 0;
    while (legs.next()) |leg| {
        if (leg[0].eql(leg[1])) continue;
        if (seen == count / 2) return leg;
        seen += 1;
    }
    return null;
}
