const std = @import("std");
const prim = @import("prim");
const sketch = @import("../sketch.zig");

const Slot = sketch.Slot;
const Point = sketch.Point;

/// The border place under a horizontal tip: at the box's left face the first display cell stands
/// under the tip, at its right face the last; the row reads left to right. With `flip` the drawing
/// is turned upside down afterwards, so the row goes above here.
pub fn place(ordinary: Slot, flip: bool) Slot {
    std.debug.assert(!ordinary.vertical());
    const w: i32 = @intCast(@max(prim.displayWidth(ordinary.text), 1));
    var s = ordinary;
    s.place = .border;
    s.first_host = 1;
    s.last_host = 1;
    const tip = s.tip();
    s.row = if (flip) tip.y - 1 else tip.y + 1;
    if (s.step.x < 0) {
        s.first = tip.x;
        s.last = tip.x + w - 1;
    } else {
        s.last = tip.x;
        s.first = tip.x - w + 1;
    }
    return s;
}

/// Whether a border slot's cells, but the one under the tip, lie on or in its end's box where the
/// box shows only plain outline or padding, and no other port touches the clearing. `ports` are the
/// other ends' ports at this box.
pub fn fits(slot: Slot, np: sketch.NodePlacement, ports: []const Point, flip: bool) bool {
    if (!covers(slot, np, ports, flip)) return false;
    for (ports) |p| if (slot.inClearing(p)) return false;
    return true;
}

/// Whether a border slot's cells, but the one under the tip, are the box's plain outline or
/// padding.
pub fn covers(slot: Slot, np: sketch.NodePlacement, ports: []const Point, flip: bool) bool {
    const under = slot.tip().x;
    var x = slot.first;
    while (x <= slot.last) : (x += 1) {
        if (x == under) continue;
        if (!free(np, .{ .x = x, .y = slot.row }, ports, flip)) return false;
    }
    return true;
}

/// A cell of the box a border label may cover: a corner, a plain stretch of outline, or padding.
fn free(np: sketch.NodePlacement, p: Point, ports: []const Point, flip: bool) bool {
    const r = np.rect;
    if (p.x < r.x or p.x >= r.right() or p.y < r.y or p.y >= r.bottom()) return false;
    for (ports) |q| if (q.x == p.x and q.y == p.y) return false;
    const h: u32 = r.h;
    const off = finalOffset(h, @intCast(p.y - r.y), flip);
    if (off == 0 or off == h - 1) return true;
    if (finalRule(np, off, flip)) return false;
    if (p.x == r.x or p.x == r.right() - 1) return true;
    const span = textSpan(np, off, flip) orelse return true;
    return p.x < span[0] or p.x > span[1];
}

fn finalOffset(h: u32, off: u32, flip: bool) u32 {
    return if (flip) h - 1 - off else off;
}

fn finalRule(np: sketch.NodePlacement, off: u32, flip: bool) bool {
    for (np.rules) |r| if (finalOffset(np.rect.h, r, flip) == off) return true;
    return false;
}

/// The columns the box's text takes on the row `off` cells below its top.
fn textSpan(np: sketch.NodePlacement, off: u32, flip: bool) ?[2]i32 {
    for (np.lines, 0..) |_, k| {
        const tl = np.textLine(k, flip) orelse return null;
        if (tl.off == off) return .{ tl.first, tl.first + @as(i32, @intCast(tl.fit.width)) - 1 };
    }
    return null;
}

test {
    _ = @import("slots_border_test.zig");
}
