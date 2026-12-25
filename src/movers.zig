//! The brush entities that move or break, as Ousia's movers (`doc/MAPS.md`
//! there): the custom properties that make a mesh one.

const std = @import("std");
const Bsp = @import("Bsp.zig");
const space = @import("space.zig");
const Entity = @import("entities.zig").Entity;

const json = std.json;

/// What an entity becomes.
pub const Mover = struct {
    properties: json.ObjectMap,
    /// From where the map has it to where it starts, in units.
    start: [3]f32 = @splat(0),
};

/// `spawnflags` of a breakable.
const only_triggered = 1;
/// `spawnflags` of a door.
const starts_open = 1;
const turns_backwards = 2;
const one_way = 16;
const stays_until_used = 32;
const turns_about_x = 64;
const turns_about_y = 128;
const only_used = 256;

/// The `material` of glass that never breaks.
const unbreakable_glass = 7;
/// Of doors that do not say, in units or degrees a second.
const door_speed = 100;

/// The mover that `entity`, made of `model`, is, or null for one that never
/// moves nor breaks here. Allocated in `arena`.
pub fn of(arena: std.mem.Allocator, entity: Entity, model: Bsp.Model) error{OutOfMemory}!?Mover {
    const class = entity.class();
    if (std.mem.eql(u8, class, "func_breakable")) return breakable(arena, entity);
    if (std.mem.eql(u8, class, "func_door")) return slidingDoor(arena, entity, model);
    if (std.mem.eql(u8, class, "func_door_rotating")) return turningDoor(arena, entity);
    return null;
}

fn breakable(arena: std.mem.Allocator, entity: Entity) error{OutOfMemory}!?Mover {
    if (has(entity, only_triggered) or entity.number("material") == unbreakable_glass) return null;
    var properties: json.ObjectMap = .empty;
    try properties.put(arena, "class", .{ .string = "breakable" });
    try properties.put(arena, "health", .{ .float = entity.number("health") orelse 0 });
    return .{ .properties = properties };
}

fn slidingDoor(arena: std.mem.Allocator, entity: Entity, model: Bsp.Model) error{OutOfMemory}!?Mover {
    const way = slidingWay(entity);
    // It goes as far as it is thick that way, less what stays in sight.
    var distance = -(entity.number("lip") orelse 0);
    for (way, model.low, model.high) |along, low, high| distance += @abs(along) * (high - low);
    if (!(distance > 0)) return null;
    var move: [3]f32 = undefined;
    for (&move, way) |*axis, along| axis.* = along * distance;
    const open = has(entity, starts_open);
    var steps: json.Array = .init(arena);
    // Blender's axes are GoldSrc's.
    for (move) |axis| try steps.append(.{ .float = (if (open) -axis else axis) * space.metres_per_unit });
    var properties = try door(arena, entity, distance);
    try properties.put(arena, "move", .{ .array = steps });
    return .{ .properties = properties, .start = if (open) move else @splat(0) };
}

fn turningDoor(arena: std.mem.Allocator, entity: Entity) error{OutOfMemory}!?Mover {
    // Ousia's turn about the vertical only.
    if (has(entity, turns_about_x) or has(entity, turns_about_y)) return null;
    const degrees = entity.number("distance") orelse 0;
    if (degrees == 0) return null;
    var properties = try door(arena, entity, @abs(degrees));
    try properties.put(arena, "swings_away", .{ .bool = !has(entity, one_way) });
    try properties.put(arena, "turn_degrees", .{ .float = if (has(entity, turns_backwards)) -degrees else degrees });
    return .{ .properties = properties };
}

/// What doors have in common; `distance` is how far it goes, in units or degrees.
fn door(arena: std.mem.Allocator, entity: Entity, distance: f32) error{OutOfMemory}!json.ObjectMap {
    var properties: json.ObjectMap = .empty;
    if (has(entity, stays_until_used)) {
        try properties.put(arena, "class", .{ .string = "elevator" });
        try properties.put(arena, "use_text", .{ .string = "Open or close" });
    } else {
        try properties.put(arena, "class", .{ .string = "door" });
        try properties.put(arena, "wait_seconds", .{ .float = entity.number("wait") orelse 0 });
    }
    // One with a name waits for a trigger to open it.
    const name: []const u8 = entity.get("targetname") orelse "";
    try properties.put(arena, "opens_on_touch", .{ .bool = !has(entity, only_used) and name.len == 0 });
    const speed = entity.number("speed") orelse 0;
    try properties.put(arena, "travel_seconds", .{ .float = distance / if (speed > 0) speed else door_speed });
    try properties.put(arena, "blocked_damage", .{ .float = entity.number("dmg") orelse 0 });
    return properties;
}

/// The way a sliding door opens, of length 1. Old editors wrote up and down as an angle of -1 and -2.
fn slidingWay(entity: Entity) [3]f32 {
    const angles = entity.numbers("angles", 3) orelse [3]f32{ 0, entity.number("angle") orelse 0, 0 };
    if (angles[0] == 0 and angles[2] == 0) {
        if (angles[1] == -1) return .{ 0, 0, 1 };
        if (angles[1] == -2) return .{ 0, 0, -1 };
    }
    const pitch = std.math.degreesToRadians(angles[0]);
    const yaw = std.math.degreesToRadians(angles[1]);
    return .{ @cos(pitch) * @cos(yaw), @cos(pitch) * @sin(yaw), -@sin(pitch) };
}

fn has(entity: Entity, flag: u32) bool {
    const flags = entity.number("spawnflags") orelse return false;
    if (!(flags >= 0 and flags < 1 << 24)) return false;
    return @as(u32, @intFromFloat(flags)) & flag != 0;
}

const testing = std.testing;

/// 64 by 8 by 100 units.
const test_model: Bsp.Model = .{ .low = .{ 0, 0, 0 }, .high = .{ 64, 8, 100 }, .origin = @splat(0), .head_nodes = @splat(0), .visible_leaves = 0, .first_face = 0, .face_count = 0 };

fn testMover(arena: std.mem.Allocator, comptime pairs: []const Entity.Pair) !?Mover {
    return of(arena, .{ .pairs = pairs }, test_model);
}

fn expectMove(expected: [3]f32, mover: Mover) !void {
    for (expected, mover.properties.get("move").?.array.items) |want, got| try testing.expectApproxEqAbs(want, @as(f32, @floatCast(got.float)), 1e-5);
}

test "a sliding door goes its own width less its lip, the way its angles say, and one that starts open closes" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const aside = (try testMover(arena, &.{ .{ .key = "classname", .value = "func_door" }, .{ .key = "angles", .value = "0 180 0" }, .{ .key = "lip", .value = "4" }, .{ .key = "speed", .value = "120" }, .{ .key = "wait", .value = "-1" } })).?;
    try expectMove(.{ -1.5, 0, 0 }, aside);
    try testing.expectApproxEqAbs(0.5, aside.properties.get("travel_seconds").?.float, 1e-6);
    try testing.expectEqual(-1, aside.properties.get("wait_seconds").?.float);
    for ([_]Entity.Pair{ .{ .key = "angle", .value = "-1" }, .{ .key = "angles", .value = "-90 0 0" } }) |up| {
        const mover = (try of(arena, .{ .pairs = &.{ .{ .key = "classname", .value = "func_door" }, up } }, test_model)).?;
        try expectMove(.{ 0, 0, 2.5 }, mover);
    }
    const open = (try testMover(arena, &.{ .{ .key = "classname", .value = "func_door" }, .{ .key = "angle", .value = "90" }, .{ .key = "spawnflags", .value = "33" } })).?;
    try expectMove(.{ 0, -0.2, 0 }, open);
    try testing.expectApproxEqAbs(8, open.start[1], 1e-5);
    try testing.expectEqualStrings("elevator", open.properties.get("class").?.string);
    // All of it is lip.
    try testing.expectEqual(null, try testMover(arena, &.{ .{ .key = "classname", .value = "func_door" }, .{ .key = "lip", .value = "64" } }));
}

test "a turning door turns as far as it says, and only upright ones do" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const back = (try testMover(arena, &.{ .{ .key = "classname", .value = "func_door_rotating" }, .{ .key = "distance", .value = "90" }, .{ .key = "spawnflags", .value = "2" } })).?;
    try testing.expectEqual(-90, back.properties.get("turn_degrees").?.float);
    try testing.expectApproxEqAbs(0.9, back.properties.get("travel_seconds").?.float, 1e-6);
    try testing.expectEqual(null, try testMover(arena, &.{ .{ .key = "classname", .value = "func_door_rotating" }, .{ .key = "distance", .value = "90" }, .{ .key = "spawnflags", .value = "64" } }));
}

test "a door opens on touch unless it is only used or has a name, and swings away unless it is one-way" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const door_pairs = [_]Entity.Pair{ .{ .key = "classname", .value = "func_door_rotating" }, .{ .key = "distance", .value = "90" } };
    const cases = [_]struct { pair: Entity.Pair, touch: bool, away: bool }{
        .{ .pair = .{ .key = "spawnflags", .value = "0" }, .touch = true, .away = true },
        .{ .pair = .{ .key = "spawnflags", .value = "256" }, .touch = false, .away = true },
        .{ .pair = .{ .key = "spawnflags", .value = "16" }, .touch = true, .away = false },
        .{ .pair = .{ .key = "targetname", .value = "gate" }, .touch = false, .away = true },
    };
    for (cases) |case| {
        const mover = (try of(arena, .{ .pairs = &(door_pairs ++ .{case.pair}) }, test_model)).?;
        try testing.expectEqual(case.touch, mover.properties.get("opens_on_touch").?.bool);
        try testing.expectEqual(case.away, mover.properties.get("swings_away").?.bool);
    }
}

test "what only a trigger breaks, and unbreakable glass, are no breakables" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const vent = (try testMover(arena, &.{ .{ .key = "classname", .value = "func_breakable" }, .{ .key = "health", .value = "15" }, .{ .key = "material", .value = "2" } })).?;
    try testing.expectEqual(15, vent.properties.get("health").?.float);
    try testing.expectEqual(null, try testMover(arena, &.{ .{ .key = "classname", .value = "func_breakable" }, .{ .key = "spawnflags", .value = "1" } }));
    try testing.expectEqual(null, try testMover(arena, &.{ .{ .key = "classname", .value = "func_breakable" }, .{ .key = "material", .value = "7" } }));
}
