const std = @import("std");
const sketch = @import("../sketch.zig");

pub const Violation = struct {
    kind: Kind,
    message: []const u8,

    pub const Kind = enum {
        path_through_interior,
        edge_unrouted,
    };
};

pub const ValidationResult = union(enum) {
    ok,
    failed: []const Violation,
};

pub const Counts = struct {
    path_through_interior: u32 = 0,
    edge_unrouted: u32 = 0,
};

pub fn counts(vr: ValidationResult) Counts {
    var c: Counts = .{};
    switch (vr) {
        .ok => {},
        .failed => |violations| for (violations) |v| switch (v.kind) {
            .path_through_interior => c.path_through_interior += 1,
            .edge_unrouted => c.edge_unrouted += 1,
        },
    }
    return c;
}

pub fn validate(
    allocator: std.mem.Allocator,
    s: sketch.Sketch,
) !ValidationResult {
    var violations: std.ArrayList(Violation) = .empty;
    errdefer violations.deinit(allocator);

    try checkUnrouted(allocator, s, &violations);
    try checkPathInteriors(allocator, s, &violations);
    try checkRails(allocator, s, &violations);

    if (violations.items.len == 0) {
        violations.deinit(allocator);
        return .ok;
    }
    const owned = try violations.toOwnedSlice(allocator);
    return .{ .failed = owned };
}

fn emit(
    allocator: std.mem.Allocator,
    violations: *std.ArrayList(Violation),
    kind: Violation.Kind,
    comptime fmt: []const u8,
    args: anytype,
) !void {
    const msg = try std.fmt.allocPrint(allocator, fmt, args);
    try violations.append(allocator, .{ .kind = kind, .message = msg });
}

pub fn portsOnRules(s: sketch.Sketch) u32 {
    var n: u32 = 0;
    for (s.edges) |edge| for ([2]sketch.Port{ edge.port_from, edge.port_to }) |port| {
        const p = sketch.placementById(s.nodes, port.node) orelse continue;
        if (p.isRule(port.side, port.offset)) n += 1;
    };
    return n;
}

pub fn checkUnrouted(
    allocator: std.mem.Allocator,
    s: sketch.Sketch,
    violations: *std.ArrayList(Violation),
) !void {
    for (s.edges) |edge| {
        if (edge.routed()) continue;
        try emit(allocator, violations, .edge_unrouted, "edge {d} ({d} -> {d}) has no polyline; unrouted", .{ edge.id, edge.from, edge.to });
    }
}

pub fn checkPathInteriors(
    allocator: std.mem.Allocator,
    s: sketch.Sketch,
    violations: *std.ArrayList(Violation),
) !void {
    for (s.edges) |edge| {
        if (edge.polyline.len < 2) continue;

        var seg_idx: usize = 0;
        while (seg_idx + 1 < edge.polyline.len) : (seg_idx += 1) {
            const a = edge.polyline[seg_idx];
            const b = edge.polyline[seg_idx + 1];

            for (s.nodes) |node| {
                const is_first_seg = seg_idx == 0;
                const is_last_seg = seg_idx + 2 == edge.polyline.len;
                if (is_first_seg and node.id == edge.from) continue;
                if (is_last_seg and node.id == edge.to) continue;

                if (node.rect.runIntrudes(a, b)) {
                    try emit(allocator, violations, .path_through_interior, "edge {d} segment ({d},{d})->({d},{d}) crosses interior of node {d}", .{ edge.id, a.x, a.y, b.x, b.y, node.id });
                }
            }
        }
    }
}

pub fn checkRails(
    allocator: std.mem.Allocator,
    s: sketch.Sketch,
    violations: *std.ArrayList(Violation),
) !void {
    for (s.rails) |rail| {
        for (s.nodes) |node| {
            var si: usize = 0;
            while (si + 1 < rail.stem.len) : (si += 1) {
                if (si == 0 and node.id == rail.pivot) continue;
                if (node.rect.runIntrudes(rail.stem[si], rail.stem[si + 1])) {
                    try emit(allocator, violations, .path_through_interior, "rail stem segment ({d},{d})->({d},{d}) crosses interior of node {d}", .{ rail.stem[si].x, rail.stem[si].y, rail.stem[si + 1].x, rail.stem[si + 1].y, node.id });
                }
            }
            if (node.rect.runIntrudes(rail.crossbar[0], rail.crossbar[1])) {
                try emit(allocator, violations, .path_through_interior, "rail crossbar ({d},{d})->({d},{d}) crosses interior of node {d}", .{ rail.crossbar[0].x, rail.crossbar[0].y, rail.crossbar[1].x, rail.crossbar[1].y, node.id });
            }
            for (rail.taps) |tap| {
                if (node.id == tap.node) continue;
                if (node.rect.runIntrudes(tap.at, tap.landing)) {
                    try emit(allocator, violations, .path_through_interior, "rail tap for edge {d} ({d},{d})->({d},{d}) crosses interior of node {d}", .{ tap.edge, tap.at.x, tap.at.y, tap.landing.x, tap.landing.y, node.id });
                }
            }
        }
    }
}

test {
    _ = @import("validate_test.zig");
}
