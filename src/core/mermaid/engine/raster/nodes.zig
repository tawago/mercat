const std = @import("std");
const sketch = @import("../sketch.zig");
const lattice = @import("../lattice.zig");
const geo = @import("geometry.zig");
const node_shapes = @import("node_shapes.zig");
const colour_mod = @import("colour.zig");

const log = std.log.scoped(.@"mermaid.raster.nodes");

pub fn rasterizeNodes(
    lat: *lattice.Lattice,
    s: sketch.Sketch,
) u32 {
    var written: u32 = 0;
    for (s.nodes) |np| {
        if (!geo.rectFitsLattice(np.rect, lat)) {
            log.debug(
                "raster/nodes: node {d} rect ({d},{d},{d}x{d}) out of bounds for lattice {d}x{d}; skipping",
                .{ np.id, np.rect.x, np.rect.y, np.rect.w, np.rect.h, lat.width, lat.height },
            );
            continue;
        }
        rasterizeRect(lat, np);
        node_shapes.tagShape(lat, np);
        node_shapes.rasterizeSubroutineInner(lat, np);
        node_shapes.rasterizeRules(lat, np);
        written += 1;
    }
    return written;
}

fn rasterizeRect(lat: *lattice.Lattice, np: sketch.NodePlacement) void {
    const colour = colour_mod.ofNode(lat, np);
    const rx: u32 = @intCast(np.rect.x);
    const ry: u32 = @intCast(np.rect.y);
    const rw: u32 = np.rect.w;
    const rh: u32 = np.rect.h;
    const x_last: u32 = rx + rw - 1;
    const y_last: u32 = ry + rh - 1;

    if (rw == 1 or rh == 1) {
        writeThinRect(lat, np, rx, ry, x_last, y_last);
        return;
    }

    writeBorder(lat, rx, ry, np.id, colour, .corner_nw, .{ .e = true, .s = true });
    writeBorder(lat, x_last, ry, np.id, colour, .corner_ne, .{ .w = true, .s = true });
    writeBorder(lat, x_last, y_last, np.id, colour, .corner_se, .{ .w = true, .n = true });
    writeBorder(lat, rx, y_last, np.id, colour, .corner_sw, .{ .e = true, .n = true });

    var x: u32 = rx + 1;
    while (x < x_last) : (x += 1) {
        writeBorder(lat, x, ry, np.id, colour, .edge_n, .{ .e = true, .w = true });
        writeBorder(lat, x, y_last, np.id, colour, .edge_s, .{ .e = true, .w = true });
    }

    var y: u32 = ry + 1;
    while (y < y_last) : (y += 1) {
        writeBorder(lat, rx, y, np.id, colour, .edge_w, .{ .n = true, .s = true });
        writeBorder(lat, x_last, y, np.id, colour, .edge_e, .{ .n = true, .s = true });
    }

    var iy: u32 = ry + 1;
    while (iy < y_last) : (iy += 1) {
        var ix: u32 = rx + 1;
        while (ix < x_last) : (ix += 1) {
            writeInterior(lat, ix, iy, np.id, colour);
        }
    }
}

fn writeThinRect(
    lat: *lattice.Lattice,
    np: sketch.NodePlacement,
    rx: u32,
    ry: u32,
    x_last: u32,
    y_last: u32,
) void {
    const colour = colour_mod.ofNode(lat, np);
    if (rx == x_last and ry == y_last) {
        writeBorder(lat, rx, ry, np.id, colour, .corner_nw, .{});
        return;
    }
    if (ry == y_last) {
        writeBorder(lat, rx, ry, np.id, colour, .corner_nw, .{ .e = true });
        var x: u32 = rx + 1;
        while (x < x_last) : (x += 1) {
            writeBorder(lat, x, ry, np.id, colour, .edge_n, .{ .e = true, .w = true });
        }
        writeBorder(lat, x_last, ry, np.id, colour, .corner_ne, .{ .w = true });
        return;
    }
    writeBorder(lat, rx, ry, np.id, colour, .corner_nw, .{ .s = true });
    var y: u32 = ry + 1;
    while (y < y_last) : (y += 1) {
        writeBorder(lat, rx, y, np.id, colour, .edge_w, .{ .n = true, .s = true });
    }
    writeBorder(lat, rx, y_last, np.id, colour, .corner_sw, .{ .n = true });
}

fn writeBorder(
    lat: *lattice.Lattice,
    x: u32,
    y: u32,
    node: lattice.NodeId,
    colour: u8,
    role: lattice.BorderRole,
    nbrs: lattice.Neighbours,
) void {
    const cell = lat.at(x, y);
    if (cell.occupant != .empty) {
        log.debug(
            "raster/nodes: cell ({d},{d}) already occupied; skipping border write for node {d}",
            .{ x, y, node },
        );
        return;
    }
    cell.* = .{
        .occupant = .{ .node_border = .{ .node = node, .role = role } },
        .neighbours = nbrs,
        .colour = colour,
    };
}

fn writeInterior(
    lat: *lattice.Lattice,
    x: u32,
    y: u32,
    node: lattice.NodeId,
    colour: u8,
) void {
    const cell = lat.at(x, y);
    if (cell.occupant != .empty) {
        log.debug(
            "raster/nodes: cell ({d},{d}) already occupied; skipping interior write for node {d}",
            .{ x, y, node },
        );
        return;
    }
    cell.* = .{
        .occupant = .{ .node_interior = node },
        .neighbours = .{},
        .colour = colour,
    };
}
