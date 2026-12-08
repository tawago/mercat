const std = @import("std");
const sketch = @import("../sketch.zig");
const node_geom = @import("node_geom.zig");

const NodeGeom = node_geom.NodeGeom;

pub fn vertical(a: std.mem.Allocator, s: sketch.Sketch, direction: sketch.Direction) error{OutOfMemory}!sketch.Sketch {
    var out = try s.moved(a, sketch.Motion.flip(false, s.bbox));
    out.direction = direction;
    return out;
}

pub fn applyDirection(geom: []NodeGeom, dir: sketch.Direction) void {
    switch (dir) {
        .TD => {},
        .BT => unreachable,
        .LR, .RL => {
            for (geom) |*g| {
                const ox = g.x;
                const oy = g.y;
                const ow = g.w;
                const oh = g.h;
                g.x = oy;
                g.y = ox;
                g.w = oh;
                g.h = ow;
            }
        },
    }
}

test {
    _ = @import("mirror_test.zig");
}
