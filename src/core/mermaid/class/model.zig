const std = @import("std");
const prim = @import("prim");

pub const Direction = prim.Direction;

pub const Mark = enum {
    none,
    triangle,
    diamond_filled,
    diamond_hollow,
    arrow,
    circle,

    pub fn structural(self: Mark) bool {
        return switch (self) {
            .triangle, .diamond_filled, .diamond_hollow => true,
            .none, .arrow, .circle => false,
        };
    }
};

pub const Line = enum { solid, dashed };

pub const RelationKind = enum {
    generalization,
    realization,
    composition,
    aggregation,
    association,
    dependency,
    link,
    dashed_link,
    lollipop,
};

pub const Class = struct {
    id: []const u8,
    name: []const u8,
    stereotypes: std.ArrayList([]const u8) = .empty,
    attributes: std.ArrayList([]const u8) = .empty,
    operations: std.ArrayList([]const u8) = .empty,
    namespace: ?usize = null,
    labelled: bool = false,
};

pub const Relation = struct {
    left: []const u8,
    right: []const u8,
    left_mark: Mark,
    right_mark: Mark,
    line: Line,
    label: ?[]const u8 = null,
    left_multiplicity: ?[]const u8 = null,
    right_multiplicity: ?[]const u8 = null,
    glued_o: bool = false,
};

pub const Note = struct {
    target: ?[]const u8,
    text: []const u8,
    namespace: ?usize = null,
    after_classes: ?usize = null,
};

pub const Namespace = struct {
    name: []const u8,
    parent: ?usize,
};

pub const Diagram = struct {
    direction: ?Direction = null,
    classes: std.ArrayList(Class) = .empty,
    relations: std.ArrayList(Relation) = .empty,
    notes: std.ArrayList(Note) = .empty,
    namespaces: std.ArrayList(Namespace) = .empty,
    styling_ignored: u32 = 0,
    unclosed: ?[]const u8 = null,
    unclosed_descr: bool = false,
    skipped: u32 = 0,

    pub fn find(self: *const Diagram, id: []const u8) ?usize {
        for (self.classes.items, 0..) |c, i| if (std.mem.eql(u8, c.id, id)) return i;
        return null;
    }

    pub fn ensure(self: *Diagram, arena: std.mem.Allocator, id: []const u8, name: []const u8) !*Class {
        if (self.find(id)) |i| {
            const c = &self.classes.items[i];
            if (!c.labelled and std.mem.eql(u8, c.name, c.id)) c.name = name;
            return c;
        }
        try self.classes.append(arena, .{ .id = id, .name = name });
        return &self.classes.items[self.classes.items.len - 1];
    }
};
