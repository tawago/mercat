const sketch = @import("../sketch.zig");
const split_mod = @import("split.zig");

pub const Final = struct {
    sr: split_mod.SplitResult,
    outer: sketch.Sketch,
    paths: []const sketch.EdgePath,
    bridges: []const sketch.EdgePath,
    rails: []const sketch.Rail,
    placements: []const sketch.NodePlacement,

    /// Where `node` stands in the joined drawing's node list.
    pub fn placeOf(self: Final, node: sketch.NodeId) usize {
        for (self.placements, 0..) |p, i| if (p.id == node) return i;
        return self.placements.len;
    }
};
