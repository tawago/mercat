const std = @import("std");
const prim = @import("prim");
const sg = @import("../engine/sem_graph.zig");
const builder = @import("parse/builder.zig");
const token = @import("parse/token.zig");

const Scanner = token.Scanner;
const Token = token.Token;
const NodeId = sg.NodeId;

pub const ParseError = error{ UnexpectedToken, UnterminatedSubgraph, InvalidDirection, InvalidNode, OutOfMemory };

pub fn parse(allocator: std.mem.Allocator, source: []const u8) ParseError!sg.SemGraph {
    const arena = try allocator.create(std.heap.ArenaAllocator);
    arena.* = std.heap.ArenaAllocator.init(allocator);
    errdefer {
        arena.deinit();
        allocator.destroy(arena);
    }
    var p: Parser = .{ .sc = .{ .src = source }, .b = .{ .a = arena.allocator() } };
    try p.header();
    try p.body();
    var graph = try p.b.finish();
    graph.direction = p.direction;
    graph.skipped_lines = p.skipped;
    graph.arena = arena;
    return graph;
}

const Parser = struct {
    sc: Scanner,
    b: builder.Builder,
    direction: sg.Direction = .TD,
    skipped: u32 = 0,
    sources: std.ArrayList(NodeId) = .empty,
    targets: std.ArrayList(NodeId) = .empty,
    names: std.ArrayList([]const u8) = .empty,

    fn peek(p: *Parser) Token {
        return p.sc.peek();
    }

    fn accept(p: *Parser, kind: token.Kind) ?Token {
        return if (p.peek().kind == kind) p.sc.next() else null;
    }

    fn skipLine(p: *Parser) void {
        while (true) switch (p.sc.next().kind) {
            .newline, .semicolon, .eof => return,
            else => {},
        };
    }

    fn header(p: *Parser) ParseError!void {
        while (p.accept(.newline) != null) {}
        if (p.accept(.header) == null) return;
        if (p.accept(.dir)) |t| {
            p.direction = direction(t);
        } else switch (p.peek().kind) {
            .newline, .eof, .semicolon => {},
            else => return error.InvalidDirection,
        }
        if (p.accept(.newline) == null) _ = p.accept(.semicolon);
    }

    fn body(p: *Parser) ParseError!void {
        while (true) {
            const start = p.sc;
            const t = p.sc.next();
            switch (t.kind) {
                .eof => return if (p.b.open != null) error.UnterminatedSubgraph,
                .newline, .semicolon => {},
                .end => if (p.b.closeCluster()) p.skipLine(),
                .subgraph => try p.openSubgraph(),
                .class_def => try p.classDef(),
                .class => try p.classAssignment(),
                .direction => {
                    if (p.accept(.dir)) |dir| if (p.b.open) |c| {
                        p.b.clusters.items[c].direction = direction(dir);
                    };
                    p.skipLine();
                },
                else => try p.statementOrSkip(start, t),
            }
        }
    }

    fn openSubgraph(p: *Parser) ParseError!void {
        const raw_id = switch (p.peek().kind) {
            .id, .dir, .string => p.sc.next().text,
            .newline, .eof => "",
            else => return error.UnexpectedToken,
        };
        var label = raw_id;
        const open = p.peek();
        if (open.kind == .open and open.text[0] == '[') {
            _ = p.sc.next();
            label = try prim.labelBreaks(p.b.a, p.sc.rawUntil("]", false));
        }
        p.skipLine();
        try p.b.openCluster(raw_id, label);
    }

    fn classDef(p: *Parser) ParseError!void {
        if (p.peek().kind != .id) return p.skipLine();
        try p.takeNames();
        const stroke = builder.strokeOf(styleText(p.sc.until("\n;")));
        for (p.names.items) |name| try p.b.classes.put(p.b.a, name, stroke orelse p.b.stroke(name));
    }

    fn classAssignment(p: *Parser) ParseError!void {
        try p.takeNames();
        const class = p.peek();
        if (class.kind == .id) for (p.names.items) |name| {
            _ = try p.b.node(name);
            try p.b.attached.append(p.b.a, .{ name, class.text });
        };
        p.skipLine();
    }

    fn styleDirective(p: *Parser) ParseError!void {
        try p.takeNames();
        const stroke = builder.strokeOf(p.restOfLine()) orelse return;
        for (p.names.items) |name| try p.b.node_strokes.append(p.b.a, .{ name, stroke });
    }

    fn linkStyle(p: *Parser) ParseError!void {
        try p.takeNames();
        const stroke = builder.strokeOf(builder.linkProps(p.restOfLine())) orelse return;
        for (p.names.items) |name| {
            const index: ?u32 = if (std.mem.eql(u8, name, "default")) null else std.fmt.parseInt(u32, name, 10) catch continue;
            try p.b.link_strokes.append(p.b.a, .{ index, stroke });
        }
    }

    fn takeNames(p: *Parser) ParseError!void {
        p.names.clearRetainingCapacity();
        while (p.accept(.id)) |name| {
            try p.names.append(p.b.a, name.text);
            if (p.accept(.comma) == null) break;
        }
    }

    fn restOfLine(p: *Parser) []const u8 {
        const start = p.sc.pos;
        p.skipLine();
        return styleText(p.sc.src[start..p.sc.pos]);
    }

    fn statementOrSkip(p: *Parser, start: Scanner, first: Token) ParseError!void {
        if (first.kind == .id) {
            if (std.mem.eql(u8, first.text, "style")) return p.styleDirective();
            if (std.mem.eql(u8, first.text, "linkStyle")) return p.linkStyle();
            if (std.mem.eql(u8, first.text, "click") or std.mem.eql(u8, first.text, "call")) return p.skipLine();
        }
        p.sc = start;
        const mark = p.b.begin();
        p.statement() catch |err| {
            if (err == error.OutOfMemory or lineHasLink(start)) return err;
            p.b.rollback(mark);
            p.sc = start;
            p.skipLine();
            p.skipped += 1;
        };
    }

    fn statement(p: *Parser) ParseError!void {
        try p.refs(&p.sources, true);
        while (p.peek().link) |link| {
            _ = p.sc.next();
            var label = link.label;
            if (p.accept(.pipe) != null) label = p.sc.rawUntil("|", false);
            if (label) |text| label = try prim.labelBreaks(p.b.a, text);
            try p.refs(&p.targets, false);
            for (p.sources.items) |from| for (p.targets.items) |to| try p.b.addEdge(from, to, link, label);
            std.mem.swap(std.ArrayList(NodeId), &p.sources, &p.targets);
        }
        switch (p.peek().kind) {
            .newline, .semicolon => _ = p.sc.next(),
            .eof, .end => {},
            else => return error.UnexpectedToken,
        }
    }

    fn refs(p: *Parser, list: *std.ArrayList(NodeId), first: bool) ParseError!void {
        list.clearRetainingCapacity();
        try list.append(p.b.a, try p.ref(first));
        while (p.accept(.amp) != null) try list.append(p.b.a, try p.ref(false));
    }

    fn ref(p: *Parser, first: bool) ParseError!NodeId {
        const t = p.peek();
        if (t.kind != .id and t.kind != .dir) return error.InvalidNode;
        _ = p.sc.next();
        const after = p.peek().kind;
        if (after != .open and after != .colon and (!first or after == .link or after == .amp)) {
            if (p.b.cluster_ids.get(t.text)) |cluster| {
                return p.b.representative(cluster, if (first) .source else .target) orelse error.InvalidNode;
            }
        }
        const id = try p.b.node(t.text);
        if (after == .open) {
            const shaped = p.sc.shape();
            p.b.nodes.items[id].shape = shaped.shape;
            if (shaped.label.len > 0) p.b.nodes.items[id].label = try prim.labelBreaks(p.b.a, shaped.label);
        }
        var probe = p.sc;
        for (0..3) |_| if (probe.next().kind != .colon) return id;
        p.sc = probe;
        if (p.accept(.id)) |class| try p.b.attached.append(p.b.a, .{ t.text, class.text });
        return id;
    }
};

fn direction(dir: Token) sg.Direction {
    return prim.DirectionWord.parse(dir.text).?.direction();
}

fn styleText(raw: []const u8) []const u8 {
    const end = std.mem.indexOf(u8, raw, "%%") orelse raw.len;
    return std.mem.trimEnd(u8, raw[0..end], " \t\r\n;");
}

fn lineHasLink(from: Scanner) bool {
    var sc = from;
    while (true) switch (sc.next().kind) {
        .newline, .semicolon, .eof => return false,
        .link => return true,
        else => {},
    };
}

test {
    _ = @import("parse/parse_test.zig");
}
