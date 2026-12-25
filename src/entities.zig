//! The entities of a GoldSrc map: blocks of `"key" "value"` lines in braces.

const std = @import("std");

pub const Error = error{BadEntities};

pub const Entity = struct {
    pairs: []const Pair,

    pub const Pair = struct { key: []const u8, value: []const u8 };

    /// The value of `key`; the last one where a key repeats, as in the game.
    pub fn get(entity: Entity, key: []const u8) ?[]const u8 {
        var i = entity.pairs.len;
        while (i > 0) {
            i -= 1;
            if (std.mem.eql(u8, entity.pairs[i].key, key)) return entity.pairs[i].value;
        }
        return null;
    }

    pub fn class(entity: Entity) []const u8 {
        return entity.get("classname") orelse "";
    }

    pub fn number(entity: Entity, key: []const u8) ?f32 {
        return std.fmt.parseFloat(f32, std.mem.trim(u8, entity.get(key) orelse return null, " ")) catch null;
    }

    /// Up to `max` numbers separated by spaces; missing ones are 0.
    pub fn numbers(entity: Entity, key: []const u8, comptime max: usize) ?[max]f32 {
        var values: [max]f32 = @splat(0);
        var words = std.mem.tokenizeAny(u8, entity.get(key) orelse return null, " \t");
        for (&values) |*value| {
            value.* = std.fmt.parseFloat(f32, words.next() orelse break) catch return null;
        }
        return values;
    }

    /// The degrees it is turned about the vertical, counter-clockwise from +X.
    pub fn yaw(entity: Entity) f32 {
        return entity.number("angle") orelse (entity.numbers("angles", 3) orelse return 0)[1];
    }

    /// The map model it is made of, for a brush entity.
    pub fn model(entity: Entity) ?usize {
        const text = entity.get("model") orelse return null;
        return std.fmt.parseInt(usize, std.mem.cutPrefix(u8, text, "*") orelse return null, 10) catch null;
    }
};

/// Reads every entity. Everything is allocated in `arena`, and nothing borrows `text`.
pub fn parse(arena: std.mem.Allocator, text: []const u8) (Error || error{OutOfMemory})![]const Entity {
    var entities: std.ArrayList(Entity) = .empty;
    var rest = text;
    while (nextToken(&rest)) |open| {
        if (open != .open) return error.BadEntities;
        var pairs: std.ArrayList(Entity.Pair) = .empty;
        while (true) {
            const key = switch (nextToken(&rest) orelse return error.BadEntities) {
                .text => |key| key,
                .close => break,
                .open, .bad => return error.BadEntities,
            };
            const value = switch (nextToken(&rest) orelse return error.BadEntities) {
                .text => |value| value,
                else => return error.BadEntities,
            };
            try pairs.append(arena, .{ .key = try utf8(arena, key), .value = try utf8(arena, value) });
        }
        try entities.append(arena, .{ .pairs = pairs.items });
    }
    return entities.items;
}

const Token = union(enum) { open, close, text: []const u8, bad };

fn nextToken(rest: *[]const u8) ?Token {
    const start = std.mem.findNone(u8, rest.*, " \t\r\n") orelse return null;
    const text = rest.*[start..];
    rest.* = text[1..];
    switch (text[0]) {
        '{' => return .open,
        '}' => return .close,
        '"' => {
            const end = std.mem.findScalar(u8, rest.*, '"') orelse return .bad;
            defer rest.* = rest.*[end + 1 ..];
            return .{ .text = rest.*[0..end] };
        },
        else => return .bad,
    }
}

/// `text`, which old editors wrote in Latin-1, as UTF-8.
fn utf8(arena: std.mem.Allocator, text: []const u8) error{OutOfMemory}![]const u8 {
    if (std.unicode.utf8ValidateSlice(text)) return arena.dupe(u8, text);
    var out: std.ArrayList(u8) = .empty;
    for (text) |byte| {
        var buffer: [2]u8 = undefined;
        const len = std.unicode.utf8Encode(byte, &buffer) catch unreachable; // every byte is a code point
        try out.appendSlice(arena, buffer[0..len]);
    }
    return out.items;
}

const testing = std.testing;

test "entities are read with their repeated keys, braces in values, and Latin-1" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const parsed = try parse(arena.allocator(),
        \\{
        \\"classname" "light"
        \\"angles" "0 90 0"
        \\"message" "a } b"
        \\"_light" "255 128  0 75"
        \\"_light" "1 2 3 4"
        \\}
        \\{ "classname" "func_wall" "model" "*12" "angle" "45" }
    ++ "{ \"name\" \"caf\xe9\" }");
    try testing.expectEqual(3, parsed.len);
    try testing.expectEqualStrings("a } b", parsed[0].get("message").?);
    try testing.expectEqual([4]f32{ 1, 2, 3, 4 }, parsed[0].numbers("_light", 4).?);
    try testing.expectEqual(90, parsed[0].yaw());
    try testing.expectEqual(12, parsed[1].model().?);
    try testing.expectEqual(45, parsed[1].yaw());
    try testing.expectEqualStrings("caf\u{e9}", parsed[2].get("name").?);
}

test "broken entities are refused" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    for ([_][]const u8{ "{", "}", "{ \"key\" }", "{ \"key\" \"value }", "\"key\" \"value\"", "{ key value }" }) |text| {
        try testing.expectError(error.BadEntities, parse(arena.allocator(), text));
    }
}
