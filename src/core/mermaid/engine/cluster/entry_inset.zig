const prim = @import("prim");
const sketch = @import("../sketch.zig");
const split_mod = @import("split.zig");
const scene = @import("bridge_scene.zig");

pub const EntrySide = sketch.Dir4;

pub const EntryInset = struct {
    north: u32 = 0,
    south: u32 = 0,
    east: u32 = 0,
    west: u32 = 0,

    fn raise(self: *EntryInset, side: EntrySide, n: u32) void {
        switch (side) {
            inline else => |s| @field(self, @tagName(s)) = @max(@field(self, @tagName(s)), n),
        }
    }
    pub fn wExtra(self: EntryInset) u32 {
        return self.east + self.west;
    }
    pub fn hExtra(self: EntryInset) u32 {
        return self.north + self.south;
    }
    pub fn dxExtra(self: EntryInset) i32 {
        return @intCast(self.west);
    }
    pub fn dyExtra(self: EntryInset) i32 {
        return @intCast(self.north);
    }
};

const Leg = struct { side: EntrySide, label_w: u32, head: bool, base: u32, end_w: u32 = 0 };

const Pad = struct { x: u32, y: u32 };

pub fn entryArrivalInset(arrivals: []const split_mod.Arrival, departures: []const split_mod.Departure, super: split_mod.SuperNode, scale: u32, child: sketch.Sketch) EntryInset {
    var out: EntryInset = .{};
    if (super.synthetic) return out;
    const pad: Pad = .{ .x = prim.framePadX(scale), .y = prim.framePadY(scale) };
    for (child.nodes) |cp| {
        if (cp.cluster_id != null) continue;
        for (arrivals) |a| if (a.to == cp.id) raiseFor(&out, child, cp.rect, .{ .side = a.side, .label_w = a.label_w, .head = a.head, .base = @intFromBool(a.head), .end_w = a.end_w }, pad);
        for (departures) |d| if (d.from == cp.id) raiseFor(&out, child, cp.rect, .{ .side = d.side, .label_w = d.label_w, .head = d.tail, .base = 0, .end_w = d.end_w }, pad);
    }
    return out;
}

fn raiseFor(out: *EntryInset, s: sketch.Sketch, rect: sketch.Rect, leg: Leg, pad: Pad) void {
    if (!isEntryLayer(s, rect, leg.side)) return;
    out.raise(leg.side, leg.base);
    if (leg.end_w != 0) raiseForEndLabel(out, s, rect, leg, pad);
    if (leg.label_w == 0) return;
    const head: u32 = @intFromBool(leg.head);
    switch (leg.side) {
        .north, .south => {
            out.raise(leg.side, prim.labelRunCells(1, head) -| (pad.y - 1));
            const cc: i32 = @intCast(leg.label_w);
            const px = rect.x + @as(i32, @intCast(scene.sideOffset(rect, leg.side)));
            const start = px - @divTrunc(cc - 1, 2);
            const wall: i32 = @as(i32, @intCast(prim.label_box_clearance + 1)) - @as(i32, @intCast(pad.x));
            const need: u32 = @intCast(@max(0, @max(wall - start, start + cc + wall - @as(i32, @intCast(s.bbox.w)))));
            out.raise(.west, need);
            out.raise(.east, need);
        },
        .east, .west => out.raise(leg.side, (prim.label_box_clearance + leg.label_w + prim.label_run_margin + head) -| (pad.x - 1)),
    }
}

fn raiseForEndLabel(out: *EntryInset, s: sketch.Sketch, rect: sketch.Rect, leg: Leg, pad: Pad) void {
    const mark: u32 = if (leg.head) 1 else 0;
    switch (leg.side) {
        .north, .south => {
            out.raise(leg.side, (mark + 2) -| (pad.y - 1));
            const px = rect.x + @as(i32, @intCast(scene.sideOffset(rect, leg.side)));
            const reach = px + 3 + @as(i32, @intCast(leg.end_w)) - @as(i32, @intCast(s.bbox.w)) - @as(i32, @intCast(pad.x)) + 1;
            out.raise(.east, @intCast(@max(0, reach)));
        },
        .east, .west => out.raise(leg.side, (mark + leg.end_w + 1) -| (pad.x - 1)),
    }
}

fn isEntryLayer(s: sketch.Sketch, rect: sketch.Rect, side: EntrySide) bool {
    for (s.nodes) |n| {
        if (switch (side) {
            .north => n.rect.y < rect.y,
            .south => n.rect.bottom() > rect.bottom(),
            .west => n.rect.x < rect.x,
            .east => n.rect.right() > rect.right(),
        }) return false;
    }
    return true;
}
