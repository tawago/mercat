const std = @import("std");
const kit = @import("../../kit_test.zig");
const lk = @import("kit_test.zig");
const sg = @import("../sem_graph.zig");
const sk = @import("../sketch.zig");
const pb = @import("../base/ledger.zig");
const permits = @import("../ledger/permits.zig");
const rc = @import("route_clearance.zig");
const rp = @import("routing_polyline.zig");
const routing = @import("routing.zig");
const self_loops = @import("routing_self_loops.zig");
const fan = @import("fan.zig");
const fan_rail = @import("fan_rail.zig");
const back_edges = @import("back_edges.zig");
const port_plan = @import("port_plan.zig");

const B = lk.boxes;
const P = lk.pts;
const port = lk.port;
const eq = lk.eq;
const expect = lk.expect;
const EP = port_plan.EdgePorts;
const S2 = port(0, .south, 2);
const N2 = port(1, .north, 2);
const two = [_][4]i32{ .{ 0, 0, 5, 3 }, .{ 0, 10, 5, 3 } };

fn scene(placements: []const sk.NodePlacement, ports: []const EP) rc.Scene {
    return .{ .a = lk.arena(), .placements = placements, .ports = ports };
}

fn edge(from: u32, to: u32, arrow_from: sg.ArrowEnd) sg.Edge {
    var e = kit.mkEdge(0, from, to);
    e.arrow_from = arrow_from;
    return e;
}

fn avoids(poly: []const sk.Point, r: sk.Rect) !void {
    var legs = sk.geom.runs(poly);
    while (legs.next()) |l| try expect(!r.lineTouches(l[0].y == l[1].y, if (l[0].y == l[1].y) l[0].y else l[0].x, @min(l[0].x + l[0].y, l[1].x + l[1].y) - (if (l[0].y == l[1].y) l[0].y else l[0].x), @max(l[0].x + l[0].y, l[1].x + l[1].y) - (if (l[0].y == l[1].y) l[0].y else l[0].x)));
}

test "a run rejects a foreign node border row and accepts the clear row below; an invisible dogleg skips it too" {
    defer @import("../../kit_test.zig").reset();
    const b = B(&.{ .{ 0, 0, 5, 3 }, .{ 14, 0, 5, 3 }, .{ 6, 2, 7, 3 } });
    try expect(rc.touchesForeignNode(P(&.{ .{ 4, 1 }, .{ 4, 2 }, .{ 14, 2 }, .{ 14, 1 } }), b, 0, 1));
    try expect(!rc.touchesForeignNode(P(&.{ .{ 4, 2 }, .{ 4, 5 }, .{ 14, 5 }, .{ 14, 2 } }), b, 0, 1));
    try expect(!rc.touchesForeignNode(try rp.clearInvisiblePath(scene(b, &.{}), 0, b[0], b[1], port(0, .east, 2), port(1, .west, 2)), b, 0, 1));
}

test "a reserved departure blocks collinear occupancy and admits a perpendicular crossing, except for its own rail or a discharged edge" {
    defer @import("../../kit_test.zig").reset();
    var sc = scene(B(&.{ .{ 0, 0, 5, 3 }, .{ 0, 6, 5, 3 } }), &.{.{ .edge = 0, .source = S2, .target = port(99, .north, 0) }});
    const collinear = P(&.{ .{ 2, 3 }, .{ 2, 8 } });
    try expect(try sc.reserved(1, collinear));
    try expect(try sc.reserved(1, P(&.{ .{ 8, 3 }, .{ 2, 3 }, .{ 2, 8 } })));
    try expect(!try sc.reserved(1, P(&.{ .{ 8, 3 }, .{ 0, 3 } })));
    sc.bundles = .{ .selected_bundles = &.{.{ .id = 0, .candidate_bundle = 0, .members = &.{ 0, 1 } }} };
    try expect(!try sc.reserved(1, collinear));
    sc.bundles = .{ .discharged = &.{0} };
    try expect(!try sc.reserved(1, collinear));
}

test "a decorated terminal cell blocks even a perpendicular crossing at either end" {
    defer @import("../../kit_test.zig").reset();
    for ([_]i32{ 3, 9 }, [_]bool{ true, false }) |y, at_source| {
        const crossing = P(&.{ .{ 8, y }, .{ 0, y } });
        try expect(!try scene(B(&two), &.{.{ .edge = 0, .source = S2, .target = N2 }}).reserved(1, crossing));
        try expect(try scene(B(&two), &.{.{ .edge = 0, .source = S2, .target = N2, .source_decorated = at_source, .target_decorated = !at_source }}).reserved(1, crossing));
    }
}

test "polylineClears refuses every clearance violation regardless of membership disposition" {
    defer @import("../../kit_test.zig").reset();
    const b = B(&.{ .{ 0, 0, 5, 3 }, .{ 0, 10, 5, 3 }, .{ 10, 4, 5, 3 } });
    const rails = [_]sk.Rail{.{ .pivot = 5, .stem = P(&.{ .{ 8, 6 }, .{ 2, 6 } }), .crossbar = .{ lk.pt(2, 6), lk.pt(2, 6) }, .taps = &.{.{ .edge = 7, .node = 1, .at = lk.pt(2, 6), .landing = lk.pt(2, 10), .arrow = .filled }}, .kind = .solid }};
    const over_arrow = P(&.{ .{ 4, 9 }, .{ 2, 9 } });
    const through_foreign = P(&.{ .{ 4, 1 }, .{ 12, 1 }, .{ 12, 8 }, .{ 4, 8 } });
    const clear = P(&.{ .{ 4, 2 }, .{ 4, 8 } });
    const who: rc.Run = .{ .edge = 0, .from = 0, .to = 1 };
    var sc = scene(b, &.{});
    sc.rails = &rails;
    for ([2]?pb.MembershipDisposition{ .{ .independent = .{ .candidate_bundle = 0, .reason = .not_selected } }, .{ .selected = 0 } }) |d| {
        sc.bundles = .{ .memberships = &.{.{ .edge = 7, .source = d, .target = null }} };
        try expect(!try sc.clears(who, over_arrow));
        try expect(!try sc.clears(who, through_foreign));
        try expect(try sc.clears(who, clear));
    }
    sc.bundles = .{};
    try expect(!try sc.clears(who, through_foreign));
    try expect(try sc.clears(who, clear));
    const decorated = scene(b, &.{.{ .edge = 0, .source = S2, .target = N2, .target_decorated = true }});
    try expect(!try decorated.clears(.{ .edge = 1, .from = 0, .to = 1 }, P(&.{ .{ 8, 9 }, .{ 0, 9 } })));
    try expect(try decorated.clears(.{ .edge = 1, .from = 0, .to = 1 }, P(&.{ .{ 8, 6 }, .{ 0, 6 } })));
}

test "a decorated terminal's lateral neighbours refuse a foreign arm toward the head, admit a parallel through-run and a bend turning away" {
    defer @import("../../kit_test.zig").reset();
    const sc = scene(B(&two), &.{.{ .edge = 0, .source = S2, .target = N2, .target_decorated = true }});
    const toward = P(&.{ .{ 8, 9 }, .{ 3, 9 } });
    try expect(try sc.reserved(1, toward));
    try expect(try sc.reserved(1, P(&.{ .{ 3, 5 }, .{ 3, 9 }, .{ 0, 9 } })));
    try expect(!try sc.reserved(1, P(&.{ .{ 3, 5 }, .{ 3, 14 } })));
    try expect(!try sc.reserved(1, P(&.{ .{ 3, 5 }, .{ 3, 9 }, .{ 8, 9 } })));
    try expect(!try sc.reserved(1, P(&.{ .{ 8, 9 }, .{ 3, 9 }, .{ 3, 5 } })));
    try expect(!try scene(B(&two), &.{.{ .edge = 0, .source = S2, .target = N2 }}).reserved(1, toward));
    const side = scene(B(&.{ .{ 0, 0, 5, 3 }, .{ 12, 0, 5, 3 } }), &.{.{ .edge = 0, .source = port(0, .east, 1), .target = port(1, .west, 1), .target_decorated = true }});
    try expect(try side.reserved(1, P(&.{ .{ 11, 6 }, .{ 11, 2 } })));
    try expect(!try side.reserved(1, P(&.{ .{ 11, 6 }, .{ 11, 2 }, .{ 7, 2 } })));
    try expect(!try side.reserved(1, P(&.{ .{ 6, 2 }, .{ 16, 2 } })));
    try expect(!try side.reserved(1, P(&.{ .{ 7, 2 }, .{ 11, 2 }, .{ 11, 6 } })));
}

test "two edges the plan attached to one port do not reserve that port's cell against each other" {
    defer @import("../../kit_test.zig").reset();
    const sc = scene(B(&.{ .{ 0, 0, 5, 3 }, .{ 0, 10, 5, 3 }, .{ 10, 10, 5, 3 } }), &.{ .{ .edge = 0, .source = S2, .target = N2, .source_decorated = true }, .{ .edge = 1, .source = S2, .target = port(2, .north, 2), .source_decorated = true } });
    try expect(!try sc.reserved(1, P(&.{ .{ 2, 2 }, .{ 2, 6 }, .{ 12, 6 }, .{ 12, 10 } })));
}

test "a rail honours a foreign decorated terminal's reservation and ignores its own members'" {
    defer @import("../../kit_test.zig").reset();
    const rail: sk.Rail = .{ .pivot = 0, .stem = P(&.{ .{ 12, 2 }, .{ 12, 7 } }), .crossbar = .{ lk.pt(2, 7), lk.pt(22, 7) }, .taps = &.{ .{ .edge = 0, .node = 1, .at = lk.pt(2, 7), .landing = lk.pt(2, 10) }, .{ .edge = 1, .node = 2, .at = lk.pt(22, 7), .landing = lk.pt(22, 10) } }, .kind = .solid };
    const flat = B(&.{ .{ 10, 0, 5, 3 }, .{ 0, 10, 5, 3 }, .{ 20, 10, 5, 3 }, .{ 10, 10, 5, 3 } });
    const tall = B(&.{ .{ 10, 0, 5, 3 }, .{ 0, 10, 5, 3 }, .{ 20, 10, 5, 3 }, .{ 14, 8, 5, 3 } });
    try expect(!try scene(flat, &.{ .{ .edge = 0, .source = S2, .target = N2, .target_decorated = true }, .{ .edge = 1, .source = S2, .target = port(2, .north, 2), .target_decorated = true } }).railReserved(rail));
    try expect(!try scene(tall, &.{.{ .edge = 7, .source = port(0, .south, 0), .target = port(3, .north, 2) }}).railReserved(rail));
    try expect(try scene(tall, &.{.{ .edge = 7, .source = port(0, .south, 0), .target = port(3, .north, 2), .target_decorated = true }}).railReserved(rail));
    try expect(!try scene(flat, &.{.{ .edge = 7, .source = port(3, .south, 2), .target = N2, .target_decorated = true }}).railReserved(rail));
}

test "an outside detour bends two cells out from a decorated end and one from a plain end, and never crosses the route's own box" {
    defer @import("../../kit_test.zig").reset();
    const a = lk.arena();
    const b = B(&.{ .{ 0, 0, 5, 5 }, .{ 0, 40, 5, 5 } });
    const plain = (try rp.outsideDetour(a, .TD, b[0], b[1], S2, N2, b, 0, .{}, .{})).?;
    try eq(5, plain[1].y);
    try eq(39, plain[4].y);
    const decorated = (try rp.outsideDetour(a, .TD, b[0], b[1], S2, N2, b, 0, .{ .from = true, .to = true }, .{})).?;
    try eq(6, decorated[1].y);
    try eq(38, decorated[4].y);
    const walled = B(&.{ .{ 0, 0, 5, 5 }, .{ 0, 40, 5, 5 }, .{ -20, 5, 60, 30 } });
    const round = (try rp.outsideDetour(a, .TD, walled[0], walled[1], S2, N2, walled, 0, .{}, .{})).?;
    try expect(round[1].y >= 5 and round[4].y <= 39);
}

test "a pushed detour run takes the next gap row and is null where the push meets a box" {
    defer @import("../../kit_test.zig").reset();
    const a = lk.arena();
    const b = B(&.{ .{ 0, 0, 5, 5 }, .{ 0, 40, 5, 5 }, .{ -30, 8, 40, 3 } });
    const pushed = (try rp.outsideDetour(a, .TD, b[0], b[1], S2, N2, b, 0, .{}, .{ .source_extra = 2 })).?;
    try eq(7, pushed[1].y);
    try eq(7, pushed[2].y);
    try eq(39, pushed[4].y);
    try expect((try rp.outsideDetour(a, .TD, b[0], b[1], S2, N2, b, 0, .{}, .{ .source_extra = 3 })) == null);
    const target_pushed = (try rp.outsideDetour(a, .TD, b[0], b[1], S2, N2, b, 0, .{}, .{ .target_extra = 1 })).?;
    try eq(38, target_pushed[3].y);
    try eq(5, target_pushed[1].y);
}

test "decorated terminal pseudo-boxes cover the head cell and its laterals for foreign edges only" {
    defer @import("../../kit_test.zig").reset();
    const sc = scene(B(&two), &.{ .{ .edge = 0, .source = S2, .target = N2, .target_decorated = true }, .{ .edge = 1, .source = port(1, .east, 1), .target = port(0, .east, 1) } });
    const foreign = try sc.guarded(5);
    try eq(3, foreign.len);
    try eq(lk.rect(.{ 1, 9, 3, 1 }), foreign[2].rect);
    try eq(2, (try sc.guarded(0)).len);
}

test "members of one fused union do not block each other" {
    defer @import("../../kit_test.zig").reset();
    var sc = scene(&.{}, &.{});
    sc.existing = &.{kit.makeEdge(0, P(&.{ .{ 5, 1 }, .{ 8, 1 }, .{ 8, 8 } }), .{})};
    const candidate = P(&.{ .{ 5, 1 }, .{ 8, 1 }, .{ 8, 15 } });
    try expect(try sc.conflicts(1, candidate));
    sc.bundles = .{ .fused = &.{&.{ 0, 1 }} };
    try expect(!try sc.conflicts(1, candidate));
}

test "a route may cross a rail's run but never lie along it" {
    defer @import("../../kit_test.zig").reset();
    var sc = scene(&.{}, &.{});
    sc.rails = &.{.{ .pivot = 5, .stem = P(&.{ .{ 7, 2 }, .{ 7, 6 } }), .crossbar = .{ lk.pt(2, 6), lk.pt(12, 6) }, .taps = &.{}, .kind = .solid }};
    try expect(!try sc.ridesRail(P(&.{ .{ 4, 0 }, .{ 4, 10 } })));
    try expect(try sc.ridesRail(P(&.{ .{ 0, 6 }, .{ 20, 6 } })));
    try expect(try sc.ridesRail(P(&.{ .{ 7, 0 }, .{ 7, 10 } })));
    try expect(!try sc.ridesRail(P(&.{ .{ 12, 0 }, .{ 12, 6 }, .{ 20, 6 } })));
}

test "in a graph that refuses shared ink, a decoration's base cell refuses any other run, and a run may not travel down another box's border" {
    defer @import("../../kit_test.zig").reset();
    const b = B(&.{ .{ 0, 0, 9, 3 }, .{ 0, 9, 9, 3 } });
    const stacked = B(&.{ .{ 0, 0, 5, 3 }, .{ 2, 6, 5, 3 }, .{ 0, 14, 5, 3 } });
    for ([_]bool{ false, true }) |unshared| {
        const sc = scene(b, &.{ .{ .edge = 0, .source = port(0, .south, 6), .target = port(1, .north, 1), .unshared = unshared }, .{ .edge = 1, .source = port(0, .south, 3), .target = port(1, .north, 3), .source_decorated = true, .unshared = unshared } });
        try eq(unshared, try sc.reserved(0, P(&.{ .{ 6, 2 }, .{ 6, 4 }, .{ 1, 4 }, .{ 1, 9 } })));
        try expect(!try sc.reserved(0, P(&.{ .{ 6, 2 }, .{ 6, 5 }, .{ 1, 5 }, .{ 1, 9 } })));
        const down = scene(stacked, &.{.{ .edge = 0, .source = S2, .target = port(2, .north, 3), .unshared = unshared }});
        try eq(!unshared, try down.clears(.{ .edge = 0, .from = 0, .to = 2 }, P(&.{ .{ 2, 2 }, .{ 2, 11 }, .{ 3, 11 }, .{ 3, 14 } })));
    }
}

fn route(dir: sk.Direction, to: [4]i32, from_port: sk.Port, to_port: sk.Port, virtual: ?[4]i32, lanes: rp.Lanes, straight: rp.Straight) ![]sk.Point {
    const b = B(&.{ .{ 0, 0, 8, 3 }, to });
    const geom = lk.geoms(&.{virtual orelse .{ 0, 0, 0, 0 }}, &.{});
    return rp.routePolyline(lk.arena(), dir, b[0], b[1], from_port, to_port, if (virtual != null) &.{0} else &.{}, geom, b, lanes, straight);
}

test "the final approach is clean and the jog pad is never zero, near or far; the jog never lands on the source wall" {
    defer @import("../../kit_test.zig").reset();
    const Row = struct { dir: sk.Direction, to: [4]i32, virtual: ?[4]i32 = null, pad: ?i32 = null };
    for ([_]Row{
        .{ .dir = .TD, .to = .{ 0, 20, 8, 3 }, .virtual = .{ 2, 10, 0, 0 } },
        .{ .dir = .LR, .to = .{ 20, 0, 8, 3 }, .virtual = .{ 10, 2, 0, 0 } },
        .{ .dir = .LR, .to = .{ 20, 10, 8, 3 }, .pad = 2 },
        .{ .dir = .LR, .to = .{ 8, 10, 8, 3 }, .pad = 1 },
        .{ .dir = .TD, .to = .{ 10, 20, 8, 3 }, .pad = 2 },
        .{ .dir = .TD, .to = .{ 10, 3, 8, 3 }, .pad = 1 },
    }) |row| {
        const v = row.dir == .TD;
        const poly = try route(row.dir, row.to, if (v) port(0, .south, 4) else port(0, .east, 1), if (v) port(1, .north, 4) else port(1, .west, 1), row.virtual, .{}, .{});
        const last = poly[poly.len - 1];
        const prev = poly[poly.len - 2];
        try expect(if (v) prev.x == last.x and last.y > prev.y else prev.y == last.y and last.x > prev.x);
        if (row.pad) |pad| try eq(pad, if (v) last.y - prev.y else last.x - prev.x);
    }
    for ([_][4]i32{ .{ 3, 4, 8, 3 }, .{ 3, 5, 8, 3 } }, [_]u32{ 0, 1 }) |to, lane| {
        for ((try route(.TD, to, port(0, .south, 4), port(1, .north, 6), null, .{ .exit = lane }, .{}))[1..]) |p| try expect(p.y > 2);
    }
    for ((try route(.LR, .{ 9, 4, 8, 3 }, port(0, .east, 1), port(1, .west, 1), null, .{}, .{}))[1..]) |p| try expect(p.x > 7);
}

test "final approach reconciles a below-approach opposite-side port to the entry-side terminal, and leaves an agreeing or perpendicular approach alone" {
    defer @import("../../kit_test.zig").reset();
    const to_p = kit.mkPlacement(1, lk.rect(.{ 22, 22, 13, 3 }));
    const north = port(1, .north, 7);
    const below = P(&.{ .{ 10, 19 }, .{ 10, 26 }, .{ 29, 26 }, .{ 29, 22 } });
    const fixed = rp.reconcileTerminalSide(below, to_p, north);
    try eq(sk.Dir4.south, fixed.side);
    try eq(7, fixed.offset);
    try eq(lk.pt(29, 24), below[3]);
    const above = P(&.{ .{ 29, 20 }, .{ 29, 22 } });
    try eq(sk.Dir4.north, rp.reconcileTerminalSide(above, to_p, north).side);
    try eq(lk.pt(29, 22), above[1]);
    try eq(sk.Dir4.north, rp.reconcileTerminalSide(P(&.{ .{ 25, 22 }, .{ 29, 22 } }), to_p, north).side);
}

test "ensureBaseStub shifts a turn-at-tip descent back one cell, and leaves a straight or boxed-in final alone" {
    defer @import("../../kit_test.zig").reset();
    const corner = [_][2]i32{ .{ 70, 6 }, .{ 2, 6 }, .{ 2, 9 }, .{ 3, 9 } };
    const box = kit.mkPlacement(1, lk.rect(.{ 3, 8, 20, 3 }));
    const poly = P(&corner);
    try expect(rp.ensureBaseStub(poly, &.{box}, 0, 1));
    try std.testing.expectEqualSlices(sk.Point, P(&.{ .{ 70, 6 }, .{ 1, 6 }, .{ 1, 9 }, .{ 3, 9 } }), poly);
    const straight = P(&.{ .{ 5, 2 }, .{ 5, 9 }, .{ 5, 10 } });
    try expect(!rp.ensureBaseStub(straight, &.{}, 0, 1));
    try eq(lk.pt(5, 9), straight[1]);
    const blocked = P(&corner);
    try expect(!rp.ensureBaseStub(blocked, &.{ box, kit.mkPlacement(2, lk.rect(.{ 0, 5, 3, 6 })) }, 0, 1));
    try eq(lk.pt(2, 6), blocked[1]);
}

test "the jog never lands inside a decorated terminal cell" {
    defer @import("../../kit_test.zig").reset();
    try eq(2, rp.jogPad(1, 5, .{ .to = true }));
    try eq(2, rp.jogPad(2, 5, .{ .to = true }));
    try eq(3, rp.jogPad(10, 5, .{ .from = true }));
    try eq(4, rp.jogPad(10, 5, .{}));
    try eq(2, rp.jogPad(5, 4, .{ .from = true, .to = true }));
    try eq(2, rp.jogPad(2, 3, .{ .from = true, .to = true }));
    const poly = try route(.TD, .{ 3, 6, 8, 3 }, port(0, .south, 4), port(1, .north, 6), null, .{ .exit = 7 }, .{ .from = true, .to = true });
    try eq(4, poly.len);
    try eq(4, poly[1].y);
    try eq(4, poly[2].y);
}

test "the skip corridor enters on its entry lane above the intermediate layer and climbs with it; past its lane budget a decorated arrival stays straight" {
    defer @import("../../kit_test.zig").reset();
    const from = port(0, .south, 4);
    const to = port(1, .north, 4);
    const far = [4]i32{ 20, 20, 8, 3 };
    const v = [4]i32{ 10, 10, 4, 3 };
    for ([_]u32{ 0, 1, 3, 9 }, [_]i32{ 8, 7, 5, 3 }) |lane, y| try eq(y, (try route(.TD, far, from, to, v, .{ .entry = lane, .exit = if (lane > 1) lane else 0 }, .{}))[1].y);
    try eq(4, (try route(.TD, far, from, to, v, .{ .entry = 9, .exit = 9 }, .{ .from = true }))[1].y);
    const plain = try route(.TD, far, from, to, v, .{ .entry = 16, .exit = 16 }, .{});
    try eq(19, plain[plain.len - 2].y);
    const decorated = try route(.TD, far, from, to, v, .{ .entry = 16, .exit = 16 }, .{ .to = true });
    try eq(lk.pt(24, 18), decorated[decorated.len - 2]);
}

test "a one-layer route runs the corridor beside a box in its way instead of through it" {
    defer @import("../../kit_test.zig").reset();
    const b = B(&.{ .{ 0, 0, 8, 3 }, .{ 0, 20, 8, 3 }, .{ 0, 10, 8, 3 } });
    const poly = try rp.routePolyline(lk.arena(), .TD, b[0], b[1], port(0, .south, 4), port(1, .north, 4), &.{}, &.{}, b, .{}, .{});
    try expect(poly.len >= 4);
    try avoids(poly, b[2].rect);
    try eq(lk.pt(4, 20), poly[poly.len - 1]);
}

test "terminalsStraight refuses a turn inside a decorated terminal cell at either end and admits one two cells out" {
    defer @import("../../kit_test.zig").reset();
    const departure = P(&.{ .{ 5, 2 }, .{ 5, 3 }, .{ 9, 3 }, .{ 9, 8 } });
    try expect(!rp.terminalsStraight(departure, .{ .from = true }));
    try expect(rp.terminalsStraight(departure, .{ .to = true }));
    try expect(rp.terminalsStraight(departure, .{}));
    const arrival = P(&.{ .{ 5, 2 }, .{ 5, 7 }, .{ 9, 7 }, .{ 9, 8 } });
    try expect(!rp.terminalsStraight(arrival, .{ .to = true }));
    try expect(rp.terminalsStraight(arrival, .{ .from = true }));
    const both: rp.Straight = .{ .from = true, .to = true };
    try expect(rp.terminalsStraight(P(&.{ .{ 5, 2 }, .{ 5, 4 }, .{ 9, 4 }, .{ 9, 8 } }), both));
    try expect(rp.terminalsStraight(P(&.{ .{ 5, 2 }, .{ 5, 3 }, .{ 5, 4 }, .{ 9, 4 }, .{ 9, 8 } }), both));
    try expect(rp.terminalsStraight(P(&.{ .{ 5, 2 }, .{ 5, 8 } }), both));
}

test "satisfyApproach grows a corner-fed len-2 final into a straight base approach, and leaves blocked, formal and tip finals alone" {
    defer @import("../../kit_test.zig").reset();
    const a = lk.arena();
    const target = kit.mkPlacement(1, lk.rect(.{ 3, 10, 20, 3 }));
    const corner_fed = [_][2]i32{ .{ 4, 5 }, .{ 4, 8 }, .{ 10, 8 }, .{ 10, 10 } };
    const poly = P(&corner_fed);
    const grown = try rp.satisfyApproach(a, poly, &.{target});
    try expect(grown.ptr != poly.ptr);
    try std.testing.expectEqualSlices(sk.Point, P(&.{ .{ 4, 5 }, .{ 4, 7 }, .{ 10, 7 }, .{ 10, 10 } }), grown);
    try eq(poly.ptr, (try rp.satisfyApproach(a, poly, &.{ target, kit.mkPlacement(2, lk.rect(.{ 4, 6, 10, 3 })) })).ptr);
    try std.testing.expectEqualSlices(sk.Point, P(&corner_fed), poly);
    const formal = P(&.{ .{ 4, 5 }, .{ 4, 7 }, .{ 10, 7 }, .{ 10, 10 } });
    try eq(formal.ptr, (try rp.satisfyApproach(a, formal, &.{target})).ptr);
    const tip = P(&.{ .{ 4, 8 }, .{ 10, 8 }, .{ 10, 9 } });
    try eq(tip.ptr, (try rp.satisfyApproach(a, tip, &.{target})).ptr);
}

test "self-loop detour offsets match OFF_H=4 (east overshoot) / OFF_V=3 (vertical rise/drop) across TD/BT/LR/RL and never cross the node's own interior" {
    defer @import("../../kit_test.zig").reset();
    for ([_][2]i32{ .{ 3, 3 }, .{ 7, 3 }, .{ 20, 3 }, .{ 5, 5 }, .{ 40, 6 } }) |wh| {
        const b = B(&.{.{ 0, 0, wh[0], wh[1] }});
        const r = b[0].rect;
        for ([_]sg.Direction{ .TD, .BT, .LR, .RL }) |dir| {
            const sl = try self_loops.selfLoop(lk.arena(), dir, b[0], b);
            if (r.w >= 3 and r.h >= 3) try avoids(sl.polyline, .{ .x = 1, .y = 1, .w = r.w - 2, .h = r.h - 2 });
            if (dir == .LR or dir == .RL) {
                try eq(3, sl.polyline[1].y - (r.bottom() - 1));
                try expect(sl.polyline[3].x == sl.polyline[2].x and sl.polyline[3].y < sl.polyline[2].y);
                continue;
            }
            try eq(4, sl.polyline[1].x - (r.right() - 1));
            try eq(3, r.y - sl.polyline[2].y);
            try eq(.{ sk.Dir4.east, sk.Dir4.north, r.y }, .{ sl.port_from.side, sl.port_to.side, sl.polyline[4].y });
        }
    }
}

test "belowEastLoop lands the east re-entry with a straight base cell, and an obstacle at the nearest gap row sinks the whole fallback" {
    defer @import("../../kit_test.zig").reset();
    const b = B(&.{ .{ 0, 0, 20, 3 }, .{ 0, 4, 20, 3 } });
    const sl = try self_loops.selfLoop(lk.arena(), .TD, b[1], b);
    try eq(.{ sk.Dir4.south, sk.Dir4.east }, .{ sl.port_from.side, sl.port_to.side });
    try expect(sl.polyline[3].x - 19 >= 3);
    try eq(lk.pt(19, sl.polyline[3].y), sl.polyline[4]);
    try avoids(sl.polyline, b[0].rect);
    try avoids(sl.polyline, .{ .x = 1, .y = 5, .w = 18, .h = 1 });
    const blocked = B(&.{ .{ 0, 0, 20, 3 }, .{ 0, 4, 20, 3 }, .{ 10 + self_loops.selfLoopHalfGap(20), 7, 1, 1 } });
    const top = try self_loops.selfLoop(lk.arena(), .TD, blocked[1], blocked);
    try eq(.{ sk.Dir4.east, sk.Dir4.north }, .{ top.port_from.side, top.port_to.side });
}

test "selfLoopHalfGap keeps both south ports strictly inside [1, w-2] for every non-degenerate width; w=4 is the last degenerate one" {
    defer @import("../../kit_test.zig").reset();
    var w: i32 = 5;
    while (w <= 200) : (w += 1) {
        const k = self_loops.selfLoopHalfGap(@intCast(w));
        const half = @divTrunc(w, 2);
        try expect(k >= 1 and half - k >= 1 and half + k <= w - 2);
    }
    try eq(1, self_loops.selfLoopHalfGap(4));
}

test "the lane ladder climbs from the planned lane, then descends to lane 0, then ends" {
    defer @import("../../kit_test.zig").reset();
    var ladder = routing.LaneLadder{ .planned = 2, .lane = 2 };
    var want: u32 = 3;
    while (want <= 16) : (want += 1) try eq(.{ true, want }, .{ ladder.next(), ladder.lane });
    try eq(.{ true, 1, true, 0, false }, .{ ladder.next(), ladder.lane, ladder.next(), ladder.lane, ladder.next() });
}

test "a placement edge routes last and uncontested" {
    defer @import("../../kit_test.zig").reset();
    const s = try lk.lay("graph TD\nA-->S\nB-->S\nC-->S", .{ .fixed_sizes = &.{.{ .node = 3, .w = 13, .h = 8 }} });
    try eq(3, s.edges.len);
    for (s.edges) |e| try expect(e.polyline.len >= 2);
}

test "a discharged edge is withheld from routing entirely" {
    defer @import("../../kit_test.zig").reset();
    const a = lk.arena();
    var g = try kit.graph("graph TD\nA---Z\nB---Z\nA---B");
    g.sharing_by_place = true;
    const b = B(&.{ .{ 0, 0, 5, 3 }, .{ 5, 7, 5, 3 }, .{ 10, 0, 5, 3 } });
    const ind: pb.MembershipDisposition = .{ .independent = .{ .candidate_bundle = 0, .reason = .not_selected } };
    var job: routing.Job = .{ .a = a, .graph = g, .lg = lk.layered(3, &.{ &.{ 0, 2 }, &.{1} }, &.{ .{ 0, 1 }, .{ 2, 1 }, .{ 0, 2 } }), .geom = lk.geoms(&.{ .{ 0, 0, 5, 3 }, .{ 5, 7, 5, 3 }, .{ 10, 0, 5, 3 } }, &.{ 0, 1, 0 }), .placements = b, .ports = try port_plan.midpoint(a, g, b) };
    job.bundles = .{ .memberships = &.{ .{ .edge = 0, .source = null, .target = ind }, .{ .edge = 1, .source = null, .target = ind }, .{ .edge = 2, .source = null, .target = null } } };
    try eq(3, (try routing.buildEdges(job)).edges.len);
    job.bundles.discharged = &.{2};
    const withheld = try routing.buildEdges(job);
    try eq(2, withheld.edges.len);
    for (withheld.edges) |e| try expect(e.id != 2);
}

test "the base-approach grow is reverted when it would bend a decorated departure cell" {
    defer @import("../../kit_test.zig").reset();
    const sc = scene(B(&.{ .{ 3, 0, 5, 3 }, .{ 7, 6, 5, 3 } }), &.{});
    const shape = [_][2]i32{ .{ 5, 2 }, .{ 5, 4 }, .{ 9, 4 }, .{ 9, 6 } };
    const plain = P(&shape);
    const grown = try routing.growBaseApproach(sc, edge(0, 1, .none), plain);
    try expect(grown.ptr != plain.ptr);
    try eq(3, grown[1].y);
    const decorated = P(&shape);
    try eq(decorated.ptr, (try routing.growBaseApproach(sc, edge(0, 1, .filled), decorated)).ptr);
    try eq(4, decorated[1].y);
}

test "a back edge's stub hop keeps off a foreign decorated arrival cell" {
    defer @import("../../kit_test.zig").reset();
    const a = lk.arena();
    const b = B(&.{ .{ 0, 10, 5, 3 }, .{ 0, 0, 5, 3 }, .{ 7, 9, 5, 5 } });
    const from = port(0, .east, 1);
    const to = port(1, .east, 1);
    try eq(8, (try back_edges.backEdgePolylineAt(a, .TD, b[0], b[1], from, to, 14, b, false, .shared))[2].y);
    const guarded = try scene(b, &.{.{ .edge = 9, .source = port(1, .south, 3), .target = port(2, .north, 1), .target_decorated = true }}).guarded(3);
    try eq(14, (try back_edges.backEdgePolylineAt(a, .TD, b[0], b[1], from, to, 14, guarded, false, .shared))[2].y);
}

fn planned(placements: []const sk.NodePlacement, source: sk.Port, target: sk.Port, ink_rows: []const i32, unshared: bool) rc.Scene {
    const ink = lk.arena().alloc(sk.EdgePath, ink_rows.len) catch unreachable;
    for (ink, ink_rows, 0..) |*e, y, i| e.* = kit.makeEdge(@intCast(7 + i), P(&.{ .{ -40, y }, .{ 60, y } }), .{ .from = 50, .to = 51, .arrow_to = .none, .sides = .{ .south, .north } });
    var sc = scene(placements, lk.arena().dupe(EP, &.{.{ .edge = 0, .source = source, .target = target, .target_decorated = true }}) catch unreachable);
    sc.existing = ink;
    sc.bundles = .{ .memberships = &.{.{ .edge = 9, .source = null, .target = null }} };
    sc.unshared = unshared;
    return sc;
}

test "the detour ladder pushes a port run past a foreign jog row, and is null when every row is taken" {
    defer @import("../../kit_test.zig").reset();
    const b = B(&.{ .{ 10, 0, 5, 3 }, .{ 10, 20, 5, 3 } });
    const one = planned(b, S2, N2, &.{3}, false);
    const pushed = (try routing.detour(one, edge(0, 1, .none), b[0], b[1], one.ports[0])).?;
    try eq(.{ 12, 4, 4 }, .{ pushed[0].x, pushed[1].y, pushed[2].y });
    const three = planned(b, S2, N2, &.{ 3, 4, 5 }, false);
    try expect((try routing.detour(three, edge(0, 1, .none), b[0], b[1], three.ports[0])) == null);
}

test "a self loop lifts past foreign ink instead of lying along it" {
    defer @import("../../kit_test.zig").reset();
    const b = B(&.{.{ 10, 10, 5, 3 }});
    const clear = planned(b, port(0, .east, 1), port(0, .north, 2), &.{}, false);
    try eq(7, (try routing.selfLoopUsual(clear, edge(0, 0, .none), b[0], clear.ports[0])).polyline[2].y);
    var along = planned(b, port(0, .east, 1), port(0, .north, 2), &.{7}, false);
    along.existing = &.{kit.makeEdge(7, P(&.{ .{ 0, 7 }, .{ 40, 7 } }), .{ .from = 50, .to = 51, .arrow_to = .none, .sides = .{ .south, .north } })};
    const lifted = (try routing.selfLoopUsual(along, edge(0, 0, .none), b[0], along.ports[0])).polyline;
    try eq(5, lifted.len);
    try eq(.{ 6, 6, lk.pt(12, 10) }, .{ lifted[2].y, lifted[3].y, lifted[4] });
}

test "an unshared self loop on a top-row box rises above the top and never runs its end leg through a box above it; a shared one stays unrouted or may touch" {
    defer @import("../../kit_test.zig").reset();
    const top = B(&.{.{ 0, 0, 8, 3 }});
    const shared = planned(top, port(0, .east, 1), port(0, .north, 4), &.{}, false);
    try eq(0, (try routing.selfLoopUsual(shared, edge(0, 0, .none), top[0], shared.ports[0])).polyline.len);
    const unshared = planned(top, port(0, .east, 1), port(0, .north, 4), &.{}, true);
    const risen = (try routing.selfLoopUsual(unshared, edge(0, 0, .none), top[0], unshared.ports[0])).polyline;
    try eq(5, risen.len);
    try eq(lk.pt(11, -3), risen[2]);
    const under = B(&.{ .{ 8, 10, 5, 3 }, .{ 7, 5, 8, 3 } });
    for ([_]bool{ false, true }) |un| {
        const sc = planned(under, port(0, .east, 1), port(0, .north, 2), &.{}, un);
        const poly = (try routing.selfLoopUsual(sc, edge(0, 0, .none), under[0], sc.ports[0])).polyline;
        try expect(poly.len != 0 or !un);
        try eq(!un, rc.legTouchesForeignNode(poly, under, 0, 0));
    }
}

fn fanLine(f: fan.Fan, b: []const sk.NodePlacement, pivot: usize, peer: usize, role: fan.ChildRole, lane: u32, straight: rp.Straight) ![]sk.Point {
    const src = if (f.direction == .out) b[pivot] else b[peer];
    const dst = if (f.direction == .out) b[peer] else b[pivot];
    return rp.fanPolyline(lk.arena(), .TD, f, b[pivot], b[peer], port(src.id, .south, src.rect.w / 2), port(dst.id, .north, dst.rect.w / 2), role, lane, null, b, straight);
}

fn fanOf(direction: fan.Direction, rows: u32, labeled: bool) fan.Fan {
    return .{ .direction = direction, .pivot_idx = 0, .source_layer = 0, .peers = &.{}, .rows = rows, .labeled = labeled };
}

test "a fan rail dodges a box stacked in its way: a grid sibling, a lower grid row, an intermediate layer" {
    defer @import("../../kit_test.zig").reset();
    const out_grid = B(&.{ .{ 19, 5, 15, 3 }, .{ 17, 10, 17, 3 }, .{ 19, 15, 15, 3 } });
    const down = try fanLine(fanOf(.out, 2, false), out_grid, 0, 2, .center, 0, .{});
    try avoids(down, out_grid[1].rect);
    try eq(.{ 7, 15 }, .{ down[0].y, down[down.len - 1].y });
    const in_grid = B(&.{ .{ 19, 20, 15, 3 }, .{ 19, 5, 15, 3 }, .{ 19, 12, 15, 3 } });
    const up = try fanLine(fanOf(.in, 2, false), in_grid, 0, 1, .center, 0, .{});
    try avoids(up, in_grid[2].rect);
    try eq(.{ 7, 20 }, .{ up[0].y, up[up.len - 1].y });
    const layered = B(&.{ .{ 20, 0, 10, 3 }, .{ 50, 20, 10, 3 }, .{ 18, 6, 14, 3 } });
    const long = try fanLine(fanOf(.out, 1, false), layered, 0, 1, .leftmost, 0, .{});
    try avoids(long, layered[2].rect);
    try eq(.{ 2, 20 }, .{ long[0].y, long[long.len - 1].y });
}

test "a first-row grid peer's rail rises with its ledger lane and never past the pivot" {
    defer @import("../../kit_test.zig").reset();
    const b = B(&.{ .{ 10, 0, 5, 3 }, .{ 0, 10, 5, 3 } });
    for ([_]u32{ 0, 1, 12 }, [_]i32{ 8, 7, 3 }) |lane, y| try eq(y, (try fanLine(fanOf(.out, 2, false), b, 0, 1, .leftmost, lane, .{}))[1].y);
    const at0 = try fanLine(fanOf(.out, 2, false), b, 0, 1, .leftmost, 0, .{});
    try eq(.{ 10, at0[at0.len - 2].x, 2 }, .{ at0[at0.len - 1].y, at0[at0.len - 1].x, at0[at0.len - 1].y - at0[at0.len - 2].y });
}

test "labeled fan-OUT rail rises to the rail's labeled row for a 4-cell private descent unless it would touch the source; unlabeled stays put" {
    defer @import("../../kit_test.zig").reset();
    const b = B(&.{ .{ 20, 0, 10, 3 }, .{ 40, 8, 10, 3 } });
    try eq(6, (try fanLine(fanOf(.out, 1, false), b, 0, 1, .leftmost, 0, .{}))[1].y);
    try eq(4, (try fanLine(fanOf(.out, 1, true), b, 0, 1, .leftmost, 0, .{}))[1].y);
    try eq(3, (try fanLine(fanOf(.out, 1, true), B(&.{ .{ 20, 0, 10, 3 }, .{ 40, 5, 10, 3 } }), 0, 1, .leftmost, 0, .{}))[1].y);
}

test "a decorated source's lane clamp and dodge jog stay out of the departure cell" {
    defer @import("../../kit_test.zig").reset();
    const b = B(&.{ .{ 20, 0, 10, 3 }, .{ 40, 8, 10, 3 } });
    try eq(3, (try fanLine(fanOf(.out, 1, false), b, 0, 1, .leftmost, 3, .{}))[1].y);
    for ([_]u32{ 4, 9 }) |lane| {
        try eq(3, (try fanLine(fanOf(.out, 1, false), b, 0, 1, .leftmost, lane, .{}))[1].y);
        try eq(4, (try fanLine(fanOf(.out, 1, false), b, 0, 1, .leftmost, lane, .{ .from = true }))[1].y);
    }
    const blocked = B(&.{ .{ 20, 0, 10, 3 }, .{ 40, 20, 10, 3 }, .{ 20, 8, 10, 3 } });
    const dodged = try fanLine(fanOf(.out, 1, false), blocked, 0, 1, .leftmost, 0, .{ .from = true });
    try eq(4, dodged[1].y);
    try avoids(dodged, blocked[2].rect);
}

test "the target-side corridor ends the rail run at the corridor column, or adds a rail leg under a same-column child; the route visits each cell once" {
    defer @import("../../kit_test.zig").reset();
    for ([_]i32{ 43, 26 }, [_][4]i32{ .{ 0, 15, 35, 2 }, .{ 28, 15, 7, 2 } }) |pivot_x, blocker| {
        const b = B(&.{ .{ pivot_x, 0, 11, 3 }, .{ 26, 20, 11, 3 }, blocker });
        const poly = try fanLine(fanOf(.out, 1, false), b, 0, 1, .leftmost, 5, .{});
        try avoids(poly, b[2].rect);
        try eq(6, poly.len);
        try eq(.{ 13, 13, 18 }, .{ poly[1].y, poly[2].y, poly[3].y });
        try eq(.{ poly[2].x, lk.pt(31, 18) }, .{ poly[3].x, poly[4] });
        try expect(if (pivot_x == 43) poly[2].x > 31 and poly[2].x < 48 else poly[1].x == 31 and poly[2].x != 31);
        var seen: std.AutoHashMapUnmanaged(sk.Point, void) = .empty;
        var legs = sk.geom.runs(poly);
        while (legs.next()) |l| {
            var c = l[0];
            while (!c.eql(l[1])) : (c = c.toward(l[1])) try expect(!(try seen.fetchPut(lk.arena(), c, {}) != null));
        }
    }
}

test "a long member whose stroke clears nowhere is cut from its fan, and a fan left with one peer draws no rail" {
    defer @import("../../kit_test.zig").reset();
    const g = try kit.graph("flowchart TD\ncheck -->|yes| proc[Process item]\nproc --> loop{More?}\nloop -->|yes| proc\nloop -->|no| done((Done))\nerr --> done\nproc -.-> log[(Log store)]\nerr -.-> log\n");
    const built = try permits.build(lk.arena(), g, .joined);
    const s = try @import("../layout.zig").layout(lk.arena(), g, .{ .bundle_permits = &built.plan, .h_spacing = 2 });
    const id = struct {
        fn of(gr: sg.SemGraph, raw: []const u8) sg.NodeId {
            for (gr.nodes) |n| if (std.mem.eql(u8, n.raw_id, raw)) return n.id;
            unreachable;
        }
    }.of;
    var done_taps: usize = 0;
    for (s.rails) |rail| {
        try expect(rail.pivot != id(g, "log"));
        if (rail.pivot == id(g, "done")) done_taps = rail.taps.len;
    }
    try eq(2, done_taps);
    for (s.edges) |e| {
        const want: sk.EdgeRole = if (e.to == id(g, "log")) (if (e.from == id(g, "err")) .forward else .fan_out_dropper) else if (e.from == id(g, "err")) .member_stroke else continue;
        try eq(want, e.role);
    }
}

fn railOf(pivot: [4]i32, leaves: []const [4]i32, direction: fan.Direction, label: ?[]const u8, lane: u32) !fan_rail.Built {
    const peers = try lk.arena().alloc(fan_rail.Peer, leaves.len);
    for (peers, leaves, 0..) |*p, leaf, i| {
        var e = kit.mkEdge(@intCast(i), 0, @intCast(i + 1));
        e.label = label;
        p.* = fan_rail.nearPeer(e, kit.mkPlacement(@intCast(i + 1), lk.rect(leaf)), null, direction);
    }
    return fan_rail.build(lk.arena(), .{ .pivot = kit.mkPlacement(0, lk.rect(pivot)), .direction = direction, .peers = peers }, lane);
}

test "fan_rail.blocked rejects a built rail whose tap drop touches a foreign node's box" {
    defer @import("../../kit_test.zig").reset();
    const built = try railOf(.{ 20, 0, 10, 3 }, &.{ .{ 30, 12, 10, 3 }, .{ 60, 12, 10, 3 } }, .out, null, 0);
    const b = B(&.{ .{ 20, 0, 10, 3 }, .{ 30, 12, 10, 3 }, .{ 60, 12, 10, 3 }, .{ 33, 11, 4, 1 } });
    try expect(fan_rail.blocked(built, 0, b));
    try expect(!fan_rail.blocked(built, 0, b[0..3]));
}

test "formal base approach: rail lifts one row when the gap admits it, holds at a gap of 2; a labeled rail lifts for a 4-cell dropper" {
    defer @import("../../kit_test.zig").reset();
    const leaves = [_][4]i32{ .{ 10, 6, 6, 3 }, .{ 30, 6, 6, 3 } };
    try eq(3, (try railOf(.{ 20, 0, 10, 3 }, &leaves, .out, null, 0)).rail.crossbar[0].y);
    try eq(3, (try railOf(.{ 20, 0, 10, 3 }, &.{ .{ 10, 5, 6, 3 }, .{ 30, 5, 6, 3 } }, .out, null, 0)).rail.crossbar[0].y);
    try eq(3, (try railOf(.{ 20, 0, 10, 3 }, &leaves, .out, "x", 0)).rail.crossbar[0].y);
    try eq(5, (try railOf(.{ 20, 0, 10, 3 }, &.{ .{ 10, 10, 6, 3 }, .{ 30, 10, 6, 3 } }, .out, "x", 0)).rail.crossbar[0].y);
}

test "a long member gets a one-cell drop whose tap continues, and its tap column slides off an intermediate box" {
    defer @import("../../kit_test.zig").reset();
    var peers = [_]fan_rail.Peer{
        fan_rail.nearPeer(kit.mkEdge(0, 0, 1), kit.mkPlacement(1, lk.rect(.{ 10, 6, 6, 3 })), null, .out),
        fan_rail.nearPeer(kit.mkEdge(1, 0, 2), kit.mkPlacement(2, lk.rect(.{ 30, 14, 6, 3 })), null, .out),
    };
    peers[1].long = true;
    peers[1].column = 33;
    peers[1].line = 6;
    const built = try fan_rail.build(lk.arena(), .{ .pivot = kit.mkPlacement(0, lk.rect(.{ 20, 0, 10, 3 })), .peers = &peers }, 0);
    try eq(.{ 3, false, 6 }, .{ built.rail.crossbar[0].y, built.taps[0].continues, built.taps[0].landing.y });
    try eq(.{ true, lk.pt(33, 3), 4, 2, 33 }, .{ built.taps[1].continues, built.taps[1].at, built.taps[1].landing.y, built.taps[1].node, built.rail.crossbar[1].x });
    const b = B(&.{ .{ 15, 20, 20, 3 }, .{ 20, 10, 10, 3 }, .{ 22, 0, 6, 3 } });
    const slid = fan_rail.longColumn(25, .in, b[0], b[2], b);
    try expect(slid == 19 or slid == 30);
    try eq(32, fan_rail.longColumn(32, .in, b[0], b[2], b));
    const down = B(&.{ .{ 15, 0, 20, 3 }, .{ 20, 10, 10, 3 }, .{ 22, 20, 6, 3 } });
    const slid_out = fan_rail.longColumn(25, .out, down[0], down[2], down);
    try expect(slid_out == 19 or slid_out == 30);
}

test "a fan whose peers were lifted onto separate lanes builds no rail; a rail keeps plain cells only where the Graph states the plain-base rule and the plain member base" {
    defer @import("../../kit_test.zig").reset();
    const a = lk.arena();
    var g = try kit.graph("graph TD\nZ---A\nZ---B");
    g.sharing_by_place = true;
    const b = B(&.{ .{ 6, 0, 5, 3 }, .{ 0, 8, 5, 3 }, .{ 12, 8, 5, 3 } });
    const geom = lk.geoms(&.{ .{ 6, 0, 5, 3 }, .{ 0, 8, 5, 3 }, .{ 12, 8, 5, 3 } }, &.{ 0, 1, 1 });
    var peers = [_]fan.FanEdge{ .{ .edge_id = 0, .peer_idx = 1, .role = .leftmost }, .{ .edge_id = 1, .peer_idx = 2, .role = .rightmost } };
    const f: fan.Fan = .{ .direction = .out, .pivot_idx = 0, .source_layer = 0, .peers = &peers };
    const plan = try port_plan.midpoint(a, g, b);
    try expect((try fan_rail.resolve(a, f, g, b, geom, .{}, plan)) != null);
    peers[1].lane = 1;
    try expect((try fan_rail.resolve(a, f, g, b, geom, .{}, plan)) == null);
    peers[1].lane = 0;
    const edges = try a.dupe(sg.Edge, g.edges);
    for (edges) |*e| e.arrow_from = .filled;
    g.edges = edges;
    const bundles: pb.RealizedBundles = .{ .selected_bundles = &.{.{ .id = 0, .candidate_bundle = 0, .members = &.{ 0, 1 } }}, .memberships = &.{ .{ .edge = 0, .source = .{ .selected = 0 }, .target = null }, .{ .edge = 1, .source = .{ .selected = 0 }, .target = null } } };
    const flow = (try fan_rail.resolve(a, f, g, b, geom, bundles, plan)).?;
    try eq(.{ false, false }, .{ flow.plain_base, flow.plain_leaves });
    g.plain_base = true;
    g.plain_member_base = true;
    const ruled = (try fan_rail.resolve(a, f, g, b, geom, bundles, plan)).?;
    try eq(.{ true, true }, .{ ruled.plain_base, ruled.plain_leaves });
}
