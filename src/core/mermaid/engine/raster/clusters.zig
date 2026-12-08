const std = @import("std");
const sketch = @import("../sketch.zig");
const lattice = @import("../lattice.zig");

const log = std.log.scoped(.mermaid_raster_clusters);

pub fn rasterizeClusters(
    allocator: std.mem.Allocator,
    lat: *lattice.Lattice,
    s: sketch.Sketch,
) error{OutOfMemory}!u32 {
    if (s.clusters.len == 0) return 0;

    const order = try allocator.alloc(u32, s.clusters.len);
    defer allocator.free(order);
    for (order, 0..) |*slot, i| slot.* = @intCast(i);

    const Ctx = struct {
        frames: []const sketch.ClusterFrame,
        fn lessThan(self: @This(), a: u32, b: u32) bool {
            return self.frames[a].depth < self.frames[b].depth;
        }
    };
    std.mem.sort(u32, order, Ctx{ .frames = s.clusters }, Ctx.lessThan);

    var written: u32 = 0;
    for (order) |idx| {
        const frame = s.clusters[idx];
        if (frame.synthetic) continue;
        if (rasterizeOne(lat, frame)) {
            written += 1;
        }
    }
    return written;
}

fn rasterizeOne(lat: *lattice.Lattice, frame: sketch.ClusterFrame) bool {
    const r = frame.rect;
    if (r.w < 2 or r.h < 2) {
        log.warn("cluster {d}: degenerate rect w={d} h={d}, skipped", .{ frame.id, r.w, r.h });
        return false;
    }
    if (r.x < 0 or r.y < 0) {
        log.warn("cluster {d}: negative origin ({d},{d}), skipped", .{ frame.id, r.x, r.y });
        return false;
    }
    const x0_i = r.x;
    const y0_i = r.y;
    const x1_i = r.right() - 1;
    const y1_i = r.bottom() - 1;
    if (x1_i < 0 or y1_i < 0) return false;
    if (@as(i64, x1_i) >= @as(i64, lat.width) or @as(i64, y1_i) >= @as(i64, lat.height)) {
        log.warn(
            "cluster {d}: rect ({d},{d},{d}x{d}) exceeds lattice {d}x{d}, skipped",
            .{ frame.id, r.x, r.y, r.w, r.h, lat.width, lat.height },
        );
        return false;
    }
    const x0: u32 = @intCast(x0_i);
    const y0: u32 = @intCast(y0_i);
    const x1: u32 = @intCast(x1_i);
    const y1: u32 = @intCast(y1_i);

    tryWrite(lat, x0, y0, frame.id, .corner_nw, .{ .e = true, .s = true });
    tryWrite(lat, x1, y0, frame.id, .corner_ne, .{ .w = true, .s = true });
    tryWrite(lat, x1, y1, frame.id, .corner_se, .{ .w = true, .n = true });
    tryWrite(lat, x0, y1, frame.id, .corner_sw, .{ .e = true, .n = true });

    if (x1 > x0 + 1) {
        var x: u32 = x0 + 1;
        while (x < x1) : (x += 1) {
            tryWrite(lat, x, y0, frame.id, .edge_n, .{ .e = true, .w = true });
            tryWrite(lat, x, y1, frame.id, .edge_s, .{ .e = true, .w = true });
        }
    }

    if (y1 > y0 + 1) {
        var y: u32 = y0 + 1;
        while (y < y1) : (y += 1) {
            tryWrite(lat, x0, y, frame.id, .edge_w, .{ .n = true, .s = true });
            tryWrite(lat, x1, y, frame.id, .edge_e, .{ .n = true, .s = true });
        }
    }
    return true;
}

fn tryWrite(
    lat: *lattice.Lattice,
    x: u32,
    y: u32,
    cluster_id: lattice.ClusterId,
    role: lattice.BorderRole,
    nb: lattice.Neighbours,
) void {
    const cell = lat.at(x, y);
    const occupant: []const u8 = switch (cell.occupant) {
        .empty, .cluster_border => {
            cell.* = .{
                .occupant = .{ .cluster_border = .{ .cluster = cluster_id, .role = role } },
                .neighbours = nb,
            };
            return;
        },
        .node_border, .node_interior => "node",
        .edge_segment, .arrowhead => "edge",
        .label_char, .label_cont => "label",
    };
    log.warn(
        "cluster {d} border at ({d},{d}) conflicts with {s} cell, skipped",
        .{ cluster_id, x, y, occupant },
    );
}
