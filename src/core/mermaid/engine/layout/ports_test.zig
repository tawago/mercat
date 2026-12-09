const std = @import("std");
const kit = @import("../../kit_test.zig");
const lk = @import("kit_test.zig");
const ports = @import("ports.zig");
const pb = @import("../base/ledger.zig");
const sk = @import("../sketch.zig");

const eq = lk.eq;
const expect = lk.expect;
const joined: pb.BundlePermits = .{ .policy = .joined };

fn att(opposite: []const u8, es: pb.EndpointSide, edge_id: u32, center: i32) ports.Attachment {
    return .{ .key = .{ .opposite = opposite, .endpoint_side = es, .kind = 0, .arrow_from = 0, .arrow_to = 2, .label = null }, .edge = edge_id, .opposite_center = center };
}

fn distinct(n: u32) ![]const ports.Attachment {
    const out = try lk.arena().alloc(ports.Attachment, n);
    for (out, 0..) |*slot, i| slot.* = att(try std.fmt.allocPrint(lk.arena(), "n{d:0>3}", .{i}), .source_exit, @intCast(i), 0);
    return out;
}

fn allocate(len: u32, rules: []const u32, atts: []const ports.Attachment) ![]const ports.Assignment {
    return (try ports.allocateRuled(lk.arena(), len, rules, atts)).assigned;
}

test "offsets follow o_i = m-(p-1)+2i with pitch 2 and corners excluded on odd and even faces; with no rule rows a face allocates exactly those" {
    defer @import("../../kit_test.zig").reset();
    var len: u32 = 3;
    while (len <= 40) : (len += 1) {
        var p: u32 = 1;
        while (p <= (len - 1) / 2) : (p += 1) {
            const out = try allocate(len, &.{}, try distinct(p));
            try eq(p, out.len);
            for (out, 0..) |assignment, k| {
                const i: u32 = @intCast(k);
                try eq(.{ i, len / 2 - (p - 1) + 2 * i, ports.offsetAt(len, p, i) }, .{ assignment.ordinal, assignment.offset, assignment.offset });
                try expect(assignment.offset >= 1 and assignment.offset <= len - 2);
            }
        }
    }
}

test "demandDims needs 2*max+1 cells per axis, so p=3 does not fit a w=5 face; the capacity boundary L=2p+1 allocates and L=2p fails typed" {
    defer @import("../../kit_test.zig").reset();
    try expect(!ports.satisfiable(5, 3));
    try eq(ports.MinDims{ .w_min = 1, .h_min = 1 }, ports.demandDims(.{}));
    try eq(ports.MinDims{ .w_min = 7, .h_min = 3 }, ports.demandDims(.{ .north = 2, .south = 3, .east = 1 }));
    for (1..5) |k| {
        const p: u32 = @intCast(k);
        try eq(p, (try allocate(2 * p + 1, &.{}, try distinct(p))).len);
        try expect(try ports.allocateRuled(lk.arena(), 2 * p, &.{}, try distinct(p)) == .capacity_exceeded);
    }
}

test "attachments whose keys are byte-identical collide whatever order they arrive in; any other permutation yields the same assignments" {
    defer @import("../../kit_test.zig").reset();
    const twins = [_]ports.Attachment{ att("B", .source_exit, 9, 0), att("B", .source_exit, 4, 0) };
    try expect(try ports.allocateRuled(lk.arena(), 9, &.{}, &twins) == .key_collision);
    try expect(try ports.allocateRuled(lk.arena(), 9, &.{}, &.{ twins[1], twins[0] }) == .key_collision);
    const base = [_]ports.Attachment{ att("a", .source_exit, 0, 1), att("b", .source_exit, 1, 1), att("c", .target_entry, 2, 5), att("d", .source_exit, 3, 9) };
    const reference = try allocate(9, &.{}, &base);
    for ([_][4]usize{ .{ 3, 2, 1, 0 }, .{ 2, 0, 3, 1 } }) |perm| {
        var shuffled: [4]ports.Attachment = undefined;
        for (perm, &shuffled) |src, *s| s.* = base[src];
        for (reference, try allocate(9, &.{}, &shuffled)) |want, got| try eq(.{ want.attachment.edge, want.ordinal, want.offset }, .{ got.attachment.edge, got.ordinal, got.offset });
    }
}

test "the face order: opposite center is primary, the key breaks ties with no-label first and pinned ordinals" {
    defer @import("../../kit_test.zig").reset();
    var atts = [_]ports.Attachment{ att("n", .source_exit, 0, 10), att("n", .source_exit, 1, 2), att("n", .source_exit, 2, 10), att("n", .source_exit, 3, 10), att("n", .target_entry, 4, 10) };
    atts[0].key.label = "z";
    atts[1].key.kind = 1;
    atts[3].key.kind = 2;
    for (try allocate(11, &.{}, &atts), [_]pb.EdgeId{ 1, 2, 0, 3, 4 }, 0..) |assignment, edge, i| try eq(.{ @as(?pb.EdgeId, edge), 1 + 2 * @as(u32, @intCast(i)) }, .{ assignment.attachment.edge, assignment.offset });
}

test "a ruled face keeps every port off its rule rows, apart and inside the corners, up to its free capacity" {
    defer @import("../../kit_test.zig").reset();
    var len: u32 = 8;
    while (len <= 30) : (len += 1) for ([_][]const u32{ &.{2}, &.{ 2, 5 }, &.{len - 3}, &.{ len - 3, len - 6 }, &.{ 1, len - 2 } }) |rules| {
        if (std.mem.max(u32, rules) >= len - 1) continue;
        var d: u32 = 1;
        while (ports.satisfiable(ports.freeLen(len, rules), d)) : (d += 1) {
            const out = try allocate(len, rules, try distinct(d));
            for (out, 0..) |assignment, i| {
                try expect(std.mem.indexOfScalar(u32, rules, assignment.offset) == null and assignment.offset >= 1 and assignment.offset <= len - 2);
                if (i > 0) try expect(assignment.offset >= out[i - 1].offset + 2);
            }
        }
        try expect(try ports.allocateRuled(lk.arena(), len, rules, try distinct(d)) == .capacity_exceeded);
    };
}

test "a TD self-loop derives two typed terminals (east exit, north entry); a plain forward arrival beside one joins the side allocation" {
    defer @import("../../kit_test.zig").reset();
    const a = lk.arena();
    const loop = try kit.graph("graph TD\nX-->X");
    const derived = try ports.derive(a, loop, joined, .{}, .TD, &.{}, &.{});
    try eq(2, derived.len);
    for (derived, [_]sk.Dir4{ .east, .north }, [_]pb.EndpointSide{ .source_exit, .target_entry }) |item, side, end| {
        try eq(.{ side, end, 0, @as(?pb.EdgeId, 0) }, .{ item.side, item.attachment.key.endpoint_side, item.node, item.attachment.edge });
        try std.testing.expectEqualStrings("X", item.attachment.key.opposite);
    }
    const lr = try ports.derive(a, loop, joined, .{}, .LR, &.{}, &.{});
    try eq(.{ sk.Dir4.south, sk.Dir4.south, 2 }, .{ lr[0].side, lr[1].side, ports.sideDemand(lr, 0).south });
    var beside = try kit.graph("graph TD\nD-->Z\nZ-->Z");
    beside.sharing_by_place = true;
    const both = try ports.derive(a, beside, joined, .{}, .TD, &.{}, &.{});
    try eq(.{ 2, 0 }, .{ ports.sideDemand(both, 1).north, ports.sideDemand(both, 0).south });
    const out = try allocate(7, &.{}, try ports.forSide(a, both, 1, .north));
    try expect(out[0].offset != out[1].offset and out[0].attachment.edge.? != out[1].attachment.edge.?);
    var plain = try kit.graph("graph TD\nD-->Z");
    plain.sharing_by_place = true;
    try eq(0, (try ports.derive(a, plain, joined, .{}, .TD, &.{}, &.{})).len);
}

test "reversed exit and entry both derive to east in TD and get distinct offsets" {
    defer @import("../../kit_test.zig").reset();
    const a = lk.arena();
    const derived = try ports.derive(a, try kit.graph("graph TD\nM-->X\nY-->M"), joined, .{}, .TD, &.{ 0, 1 }, &.{});
    try eq(.{ 2, 5 }, .{ ports.sideDemand(derived, 0).east, ports.demandDims(ports.sideDemand(derived, 0)).h_min });
    const out = try allocate(5, &.{}, try ports.forSide(a, derived, 0, .east));
    try eq(.{ 2, pb.EndpointSide.source_exit, pb.EndpointSide.target_entry, 1, 3 }, .{ out.len, out[0].attachment.key.endpoint_side, out[1].attachment.key.endpoint_side, out[0].offset, out[1].offset });
}

test "a committed group consumes one rail pivot attachment keyed by its smallest member key, out or in, and the leaves keep their own" {
    defer @import("../../kit_test.zig").reset();
    const a = lk.arena();
    for ([_]pb.BundleDirection{ .out, .in }) |direction| {
        const out = direction == .out;
        const graph = try kit.graph(if (out) "graph TD\nS-->A\nS-->B" else "graph TD\nA\nB\nT\nA-->T\nB-->T");
        const pivot: u32 = if (out) 0 else 2;
        const selected: pb.MembershipDisposition = .{ .selected = 0 };
        const plan: pb.BundlePermits = .{ .policy = .joined, .groups = &.{.{ .id = 0, .direction = direction, .pivot = pivot, .members = &.{ 0, 1 } }}, .memberships = &.{ .{ .edge = 0, .source_group = if (out) 0 else null, .target_group = if (out) null else 0 }, .{ .edge = 1, .source_group = if (out) 0 else null, .target_group = if (out) null else 0 } } };
        const bundles: pb.RealizedBundles = .{ .selected_bundles = &.{.{ .id = 0, .candidate_bundle = 0, .members = &.{ 0, 1 } }}, .memberships = &.{ .{ .edge = 0, .source = if (out) selected else null, .target = if (out) null else selected }, .{ .edge = 1, .source = if (out) selected else null, .target = if (out) null else selected } } };
        const derived = try ports.derive(a, graph, plan, bundles, .TD, &.{}, &.{});
        const face = try ports.forSide(a, derived, pivot, if (out) .south else .north);
        try eq(.{ 1, ports.AttachmentClass.rail_pivot, @as(?pb.EdgeId, 0), @as(?pb.CandidateBundleId, 0), 2 }, .{ face.len, face[0].class, face[0].edge, face[0].group, face[0].members.len });
        try std.testing.expectEqualStrings("A", face[0].key.opposite);
        try eq(3, (try allocate(7, &.{}, face))[0].offset);
        for ([_]u32{ if (out) 1 else 0, if (out) 2 else 1 }) |leaf| {
            const own = try ports.forSide(a, derived, leaf, if (out) .north else .south);
            try eq(.{ 1, ports.AttachmentClass.independent }, .{ own.len, own[0].class });
        }
    }
}

test "a fused union's leaf node exits through one shared attachment" {
    defer @import("../../kit_test.zig").reset();
    const a = lk.arena();
    const graph = try kit.graph("graph TD\nA\nB\nX\nY\nA-->X\nA-->Y\nB-->X\nB-->Y");
    const plan: pb.BundlePermits = .{ .policy = .joined, .groups = &.{ .{ .id = 0, .direction = .in, .pivot = 2, .members = &.{ 0, 2 } }, .{ .id = 1, .direction = .in, .pivot = 3, .members = &.{ 1, 3 } } }, .memberships = &.{ .{ .edge = 0, .source_group = null, .target_group = 0 }, .{ .edge = 1, .source_group = null, .target_group = 1 }, .{ .edge = 2, .source_group = null, .target_group = 0 }, .{ .edge = 3, .source_group = null, .target_group = 1 } } };
    var bundles: pb.RealizedBundles = .{ .selected_bundles = &.{ .{ .id = 0, .candidate_bundle = 0, .members = &.{ 0, 2 } }, .{ .id = 1, .candidate_bundle = 1, .members = &.{ 1, 3 } } }, .memberships = &.{ .{ .edge = 0, .source = null, .target = .{ .selected = 0 } }, .{ .edge = 1, .source = null, .target = .{ .selected = 1 } }, .{ .edge = 2, .source = null, .target = .{ .selected = 0 } }, .{ .edge = 3, .source = null, .target = .{ .selected = 1 } } }, .fused = &.{&.{ 0, 1, 2, 3 }} };
    const derived = try ports.derive(a, graph, plan, bundles, .TD, &.{}, &.{});
    for ([2]u32{ 0, 1 }) |src| {
        const south = try ports.forSide(a, derived, src, .south);
        try eq(.{ 1, ports.AttachmentClass.rail_pivot, 2 }, .{ south.len, south[0].class, south[0].members.len });
        try std.testing.expectEqualStrings("X", south[0].key.opposite);
    }
    try eq(1, ports.sideDemand(derived, 2).north);
    bundles.fused = &.{};
    try eq(2, (try ports.forSide(a, try ports.derive(a, graph, plan, bundles, .TD, &.{}, &.{}), 0, .south)).len);
}
