const prim = @import("prim");
const types = @import("../types.zig");
const canvas_mod = @import("canvas.zig");

const Rect = types.Rect;

const Canvas = canvas_mod.Canvas;

fn drawWrappedTextCentered(canvas: *Canvas, rect: Rect, label: []const u8) void {
    var line: [256]u8 = undefined;
    var n: usize = 0;
    var seen: usize = 0;
    var gap = false;
    var i: usize = 0;
    while (i < label.len and seen < line.len) : (seen += 1) {
        const br = prim.breakAt(label, i, true) orelse 0;
        const tag = br == 5 or (br == 4 and i + 4 < label.len);
        if (tag or label[i] == ' ') {
            gap = true;
            i += if (tag) br else 1;
            continue;
        }
        if (gap and n > 0) {
            line[n] = ' ';
            n += 1;
        }
        gap = false;
        line[n] = label[i];
        n += 1;
        i += 1;
    }
    if (n == 0) return;
    const height: i32 = @intCast(rect.height);
    const y = rect.y + 1 + @divFloor(@max(height - 2, 1) - 1, 2);
    const x = rect.x + @divFloor(@as(i32, @intCast(rect.width)) - @as(i32, @intCast(n)), 2);
    canvas.drawText(x, y, line[0..n], .node_text);
}

pub fn drawDiamondNode(canvas: *Canvas, rect: Rect, label: []const u8) void {
    const x = rect.x;
    const y = rect.y;
    const w: i32 = @intCast(rect.width);
    const h: i32 = @intCast(rect.height);
    const mid_y = y + @divFloor(h, 2);
    const mid_x = x + @divFloor(w, 2);

    canvas.setChar(x, mid_y, '<', .node_border);
    canvas.setChar(x + w - 1, mid_y, '>', .node_border);

    if (h >= 3) {
        canvas.setChar(mid_x, y, 0x00AF, .node_border);
        canvas.setChar(mid_x, y + h - 1, '_', .node_border);
    }

    drawWrappedTextCentered(canvas, rect, label);
}
