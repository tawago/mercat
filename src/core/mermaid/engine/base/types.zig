const std = @import("std");
const unicode = @import("unicode");

pub const NodeId = u32;

pub const EdgeId = u32;

pub const ClusterId = u32;

pub const Rgb = struct {
    r: u8,
    g: u8,
    b: u8,

    pub fn fromHex(digits: []const u8) ?Rgb {
        var v: [6]u8 = undefined;
        switch (digits.len) {
            3 => for (digits, 0..) |c, i| {
                v[2 * i] = nibble(c) orelse return null;
                v[2 * i + 1] = v[2 * i];
            },
            6 => for (digits, 0..) |c, i| {
                v[i] = nibble(c) orelse return null;
            },
            else => return null,
        }
        return .{ .r = v[0] * 16 + v[1], .g = v[2] * 16 + v[3], .b = v[4] * 16 + v[5] };
    }

    fn nibble(c: u8) ?u8 {
        return switch (c) {
            '0'...'9' => c - '0',
            'a'...'f' => c - 'a' + 10,
            'A'...'F' => c - 'A' + 10,
            else => null,
        };
    }
};

pub const ColourRun = struct { start: u32, len: u32, rgb: Rgb };

pub const Direction = enum {
    TD,
    BT,
    LR,
    RL,
};

pub const DirectionWord = enum {
    LR,
    RL,
    TD,
    TB,
    BT,

    pub fn parse(word: []const u8) ?DirectionWord {
        return std.meta.stringToEnum(DirectionWord, word);
    }

    pub fn direction(self: DirectionWord) Direction {
        return switch (self) {
            .TB, .TD => .TD,
            .BT => .BT,
            .LR => .LR,
            .RL => .RL,
        };
    }
};

pub const SubgraphEdges = enum {
    bridge,
    cross,

    pub fn displayName(self: SubgraphEdges) []const u8 {
        return switch (self) {
            .bridge => "bridge",
            .cross => "cross",
        };
    }

    pub fn next(self: SubgraphEdges) SubgraphEdges {
        return switch (self) {
            .bridge => .cross,
            .cross => .bridge,
        };
    }
};

pub const geom = @import("geom.zig");
pub const box = @import("box.zig");
pub const Dir4 = geom.Dir4;
pub const Point = geom.Point;
pub const Rect = geom.Rect;

pub const ArrowKind = enum {
    none,
    open,
    filled,
    circle,
    cross,
    diamond_filled,
    diamond_hollow,
};

pub fn directional(end: ArrowKind) bool {
    return switch (end) {
        .open, .filled, .diamond_filled, .diamond_hollow => true,
        .none, .circle, .cross => false,
    };
}

pub fn blocks(arrow_from: ArrowKind, arrow_to: ArrowKind) bool {
    return directional(arrow_from) != directional(arrow_to);
}

pub const StandsFor = enum {
    arrow_free,
    forward_one_way,
    backward_one_way,
    directed,
};

pub fn memberBlocks(arrow_from: ArrowKind, arrow_to: ArrowKind, stands_for: StandsFor) bool {
    return switch (stands_for) {
        .arrow_free => blocks(arrow_from, arrow_to),
        .forward_one_way, .backward_one_way => true,
        .directed => false,
    };
}

pub fn memberArrowFree(arrow_from: ArrowKind, arrow_to: ArrowKind, stands_for: StandsFor) bool {
    return !directional(arrow_from) and !directional(arrow_to) and stands_for == .arrow_free;
}

pub const EdgeKind = enum {
    solid,
    dotted,
    thick,
    invisible,
};

pub const BridgeBuild = enum { plain, dodged, railed };

pub const Walk = enum { scored, in_order };

pub const Degradation = struct {
    walk: Walk = .scored,
    unshare_strays: bool = false,
    omit_cluster_boundaries: bool = false,
};

pub const EndLabel = struct { node: NodeId, text: []const u8, at_source: bool = false };

pub const EndLabels = [2]?EndLabel;

pub const EdgeRole = enum {
    forward,
    back_edge,
    fan_out_rail,
    fan_out_dropper,
    fan_in_rail,
    fan_in_dropper,
    member_stroke,
    self_loop,
};

pub const Shape = enum {
    rect,
    round,
    stadium,
    subroutine,
    cylinder,
    circle,
    asymmetric_right,
    rhombus,
    hexagon,
    parallelogram,
    trapezoid,
};

pub const frame_inset_x: u32 = 3;
pub const frame_inset_y: u32 = 1;

pub const label_run_margin: u32 = 1;
pub const label_side_clearance: u32 = 2;
pub const label_box_clearance: u32 = 3;

pub fn labelRunCells(along: u32, heads: u32) u32 {
    return along + 2 * label_run_margin + heads;
}

pub fn framePadX(scale: u32) u32 {
    return if (scale == 0) frame_inset_x + 1 else 2;
}

pub fn framePadY(scale: u32) u32 {
    _ = scale;
    return frame_inset_y + 1;
}

pub fn frameOverheadX(scale: u32) u32 {
    return 2 * framePadX(scale);
}

pub fn rotatedDirection(d: Direction) Direction {
    return switch (d) {
        .TD => .LR,
        .LR => .TD,
        .BT => .RL,
        .RL => .BT,
    };
}

pub const LabelAnchor = struct { x: i32, y: i32 };

pub const BackRailCtx = struct {
    active: bool = false,
    max_width: u32 = 0,
    others_right: i32 = 0,
};

pub fn edgeLabelAnchor(ax: i32, ay: i32, bx: i32, by: i32, label_w: u32, ctx: BackRailCtx) LabelAnchor {
    const mid_x: i32 = @divTrunc(ax + bx, 2);
    const mid_y: i32 = @divTrunc(ay + by, 2);
    if (ay == by) return .{ .x = mid_x, .y = mid_y - 1 };
    const right_x = mid_x + 2;
    if (ctx.active) {
        const lw: i32 = @intCast(label_w);
        const budget: i32 = @intCast(ctx.max_width);
        if (right_x + lw > budget and ctx.others_right <= budget) {
            const left = leftOfRailAnchor(ax, ay, bx, by, label_w);
            if (left.x >= 0) return left;
        }
    }
    return .{ .x = right_x, .y = mid_y };
}

pub fn leftOfRailAnchor(ax: i32, ay: i32, bx: i32, by: i32, label_w: u32) LabelAnchor {
    const mid_x: i32 = @divTrunc(ax + bx, 2);
    const mid_y: i32 = @divTrunc(ay + by, 2);
    const lw: i32 = @intCast(label_w);
    return .{ .x = mid_x - 1 - lw, .y = mid_y };
}

pub fn codepointWidth(codepoint: u21) u32 {
    return @intCast(unicode.codepointWidth(codepoint));
}

pub fn displayWidth(text: []const u8) u32 {
    return @intCast(unicode.displayWidth(text));
}

pub fn truncateToWidth(text: []const u8, max_w: u32) []const u8 {
    return unicode.clipToWidth(text, max_w);
}

pub const LINE_BREAK: u8 = '\n';

pub fn labelBreaks(a: std.mem.Allocator, text: []const u8) error{OutOfMemory}![]const u8 {
    var first: usize = 0;
    while (first < text.len and breakAt(text, first, false) == null) first += 1;
    if (first == text.len) return text;
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, text[0..first]);
    var i = first;
    while (i < text.len) {
        if (breakAt(text, i, false)) |n| {
            try out.append(a, LINE_BREAK);
            i += n;
        } else {
            try out.append(a, text[i]);
            i += 1;
        }
    }
    return out.toOwnedSlice(a);
}

pub fn breakAt(text: []const u8, i: usize, strict: bool) ?usize {
    const n = looseBreak(text, i) orelse return null;
    const tag = text[i..][0..n];
    return if (!strict or std.mem.eql(u8, tag, "<br>") or std.mem.eql(u8, tag, "<br/>")) n else null;
}

fn looseBreak(text: []const u8, i: usize) ?usize {
    if (i + 1 < text.len and text[i] == '\\' and text[i + 1] == 'n') return 2;
    if (i + 3 >= text.len or text[i] != '<') return null;
    if (std.ascii.toLower(text[i + 1]) != 'b' or std.ascii.toLower(text[i + 2]) != 'r') return null;
    var j = i + 3;
    while (j < text.len and (text[j] == ' ' or text[j] == '\t')) j += 1;
    if (j < text.len and text[j] == '/') {
        j += 1;
        while (j < text.len and (text[j] == ' ' or text[j] == '\t')) j += 1;
    }
    if (j < text.len and text[j] == '>') return j - i + 1;
    return null;
}

pub fn wrapToWidth(allocator: std.mem.Allocator, text: []const u8, width: u32) error{OutOfMemory}![]const []const u8 {
    if (width == 0) {
        const out = try allocator.alloc([]const u8, 1);
        out[0] = text;
        return out;
    }
    var lines: std.ArrayListUnmanaged([]const u8) = .empty;
    defer lines.deinit(allocator);
    var seg_it = std.mem.splitScalar(u8, text, LINE_BREAK);
    while (seg_it.next()) |segment| try wrapSegment(allocator, &lines, segment, width, true);
    return try lines.toOwnedSlice(allocator);
}

pub fn wrapAtSpaces(allocator: std.mem.Allocator, lines: *std.ArrayListUnmanaged([]const u8), segment: []const u8, width: u32) error{OutOfMemory}!void {
    if (width == 0) return lines.append(allocator, segment);
    try wrapSegment(allocator, lines, segment, width, false);
}

fn wrapSegment(allocator: std.mem.Allocator, lines: *std.ArrayListUnmanaged([]const u8), segment: []const u8, width: u32, split_long: bool) error{OutOfMemory}!void {
    var start: usize = 0;
    var end: usize = 0;
    var emitted = false;
    var words = std.mem.tokenizeScalar(u8, segment, ' ');
    while (words.next()) |word| {
        if (end > start and displayWidth(segment[start..words.index]) <= width) {
            end = words.index;
            continue;
        }
        if (end > start) try lines.append(allocator, segment[start..end]);
        emitted = emitted or end > start or displayWidth(word) > width;
        start = if (displayWidth(word) > width) words.index else words.index - word.len;
        end = words.index;
        if (start == end) try if (split_long) splitLongWord(allocator, lines, word, width) else lines.append(allocator, word);
    }
    if (end > start) try lines.append(allocator, segment[start..end]) else if (!emitted) try lines.append(allocator, segment[0..0]);
}

fn splitLongWord(allocator: std.mem.Allocator, lines: *std.ArrayListUnmanaged([]const u8), word: []const u8, width: u32) error{OutOfMemory}!void {
    var rest = word;
    while (displayWidth(rest) > width) {
        const chunk = truncateToWidth(rest, width);
        const advance = if (chunk.len == 0)
            @max(unicode.nextGlyph(rest, 0).bytes.len, 1)
        else
            chunk.len;
        try lines.append(allocator, rest[0..advance]);
        rest = rest[advance..];
    }
    if (rest.len > 0) try lines.append(allocator, rest);
}
