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
/// `spawnflags` of a button; those of doors that turn hold for one that does.
const stays_put = 1;
const only_touched = 256;

/// The `material` of glass that never breaks.
const unbreakable_glass = 7;
/// Of doors and buttons that do not say, in units or degrees a second.
const door_speed = 100;
const button_speed = 40;
const turning_button_speed = 100;
/// What a button that does not say leaves in sight, in units.
const button_lip = 4;
const button_wait_seconds = 1;
/// For a button that does not move, as something must take time.
const instant_seconds = 0.01;

/// What links an entity to others by name, kept as it is.
const link_keys = [_][]const u8{ "targetname", "target", "killtarget", "delay" };

/// The mover that `entity`, made of `model`, is, or null for one that never
/// moves nor breaks here. `entities` are all of the map's. Allocated in `arena`.
pub fn of(arena: std.mem.Allocator, entity: Entity, model: Bsp.Model, entities: []const Entity) error{OutOfMemory}!?Mover {
    const class = entity.class();
    var mover = if (std.mem.eql(u8, class, "func_breakable"))
        try breakable(arena, entity, entities)
    else if (std.mem.eql(u8, class, "func_door"))
        try slidingDoor(arena, entity, model)
    else if (std.mem.eql(u8, class, "func_door_rotating"))
        try turningDoor(arena, entity)
    else if (std.mem.eql(u8, class, "func_button") or std.mem.eql(u8, class, "func_rot_button"))
        try button(arena, entity, model)
    else
        null;
    if (mover) |*made| for (link_keys) |key| {
        const value = entity.get(key) orelse continue;
        if (value.len > 0) try made.properties.put(arena, key, .{ .string = value });
    };
    return mover;
}

fn breakable(arena: std.mem.Allocator, entity: Entity, entities: []const Entity) error{OutOfMemory}!?Mover {
    const shots_break = !has(entity, only_triggered) and entity.number("material") != unbreakable_glass;
    if (!shots_break and !isSetOff(entities, entity.get("targetname") orelse "")) return null;
    var properties: json.ObjectMap = .empty;
    try properties.put(arena, "class", .{ .string = "breakable" });
    try properties.put(arena, "health", .{ .float = entity.number("health") orelse 0 });
    if (!shots_break) try properties.put(arena, "breaks_on_shots", .{ .bool = false });
    return .{ .properties = properties };
}

/// Whether anything in the map sets off or removes what is called `name`. Bomb
/// sites do not count: until there is a bomb, what it blows up is a wall.
fn isSetOff(entities: []const Entity, name: []const u8) bool {
    if (name.len == 0) return false;
    for (entities) |entity| {
        if (std.mem.eql(u8, entity.class(), "func_bomb_target")) continue;
        for ([_][]const u8{ "target", "killtarget" }) |key| {
            if (std.mem.eql(u8, entity.get(key) orelse continue, name)) return true;
        }
        if (!std.mem.eql(u8, entity.class(), "multi_manager")) continue;
        for (entity.pairs) |pair| if (std.mem.eql(u8, std.mem.sliceTo(pair.key, '#'), name)) return true;
    }
    return false;
}

fn button(arena: std.mem.Allocator, entity: Entity, model: Bsp.Model) error{OutOfMemory}!Mover {
    var properties: json.ObjectMap = .empty;
    const wait = entity.number("wait") orelse 0;
    if (has(entity, stays_until_used) and wait != -1) {
        try properties.put(arena, "class", .{ .string = "elevator" });
    } else {
        try properties.put(arena, "class", .{ .string = "door" });
        try properties.put(arena, "wait_seconds", .{ .float = if (wait == 0) button_wait_seconds else wait });
    }
    try properties.put(arena, "use_text", .{ .string = "Press" });
    try properties.put(arena, "opens_on_use", .{ .bool = !has(entity, only_touched) });
    try properties.put(arena, "opens_on_touch", .{ .bool = has(entity, only_touched) });
    try properties.put(arena, "blocked_damage", .{ .float = 0 });
    var distance: f32 = 0;
    var speed: f32 = button_speed;
    if (std.mem.eql(u8, entity.class(), "func_rot_button")) {
        speed = turning_button_speed;
        if (!has(entity, turns_about_x) and !has(entity, turns_about_y)) distance = entity.number("distance") orelse 0;
        if (distance != 0) try properties.put(arena, "turn_degrees", .{ .float = if (has(entity, turns_backwards)) -distance else distance });
    } else if (!has(entity, stays_put)) {
        const lip = entity.number("lip") orelse 0;
        distance = slideDistance(entity, model, if (lip == 0) button_lip else lip);
        if (distance < 1) distance = 0;
        if (distance != 0) try properties.put(arena, "move", try moveOf(arena, slidingWay(entity), distance));
    }
    if (entity.number("speed")) |own| if (own > 0) {
        speed = own;
    };
    try properties.put(arena, "travel_seconds", .{ .float = if (distance == 0) instant_seconds else @abs(distance) / speed });
    return .{ .properties = properties };
}

fn slidingDoor(arena: std.mem.Allocator, entity: Entity, model: Bsp.Model) error{OutOfMemory}!?Mover {
    const way = slidingWay(entity);
    const distance = slideDistance(entity, model, entity.number("lip") orelse 0);
    if (!(distance > 0)) return null;
    const open = has(entity, starts_open);
    var properties = try door(arena, entity, distance);
    try properties.put(arena, "move", try moveOf(arena, way, if (open) -distance else distance));
    return .{ .properties = properties, .start = if (open) .{ way[0] * distance, way[1] * distance, way[2] * distance } else @splat(0) };
}

/// How far `entity` slides, in units: as far as it is thick that way, less `lip`, which stays in sight.
fn slideDistance(entity: Entity, model: Bsp.Model, lip: f32) f32 {
    var distance = -lip;
    for (slidingWay(entity), model.low, model.high) |along, low, high| distance += @abs(along) * (high - low);
    return distance;
}

/// The `move` of something that goes `distance` units along `way`.
fn moveOf(arena: std.mem.Allocator, way: [3]f32, distance: f32) error{OutOfMemory}!json.Value {
    var steps: json.Array = .init(arena);
    // Blender's axes are GoldSrc's.
    for (way) |along| try steps.append(.{ .float = along * distance * space.metres_per_unit });
    return .{ .array = steps };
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
    // One with a name waits for what is linked to it.
    const name: []const u8 = entity.get("targetname") orelse "";
    const named = name.len > 0;
    try properties.put(arena, "opens_on_touch", .{ .bool = !has(entity, only_used) and !named });
    try properties.put(arena, "opens_on_use", .{ .bool = has(entity, only_used) or !named });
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
    return of(arena, .{ .pairs = pairs }, test_model, &.{});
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
        const mover = (try of(arena, .{ .pairs = &.{ .{ .key = "classname", .value = "func_door" }, up } }, test_model, &.{})).?;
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
    const cases = [_]struct { pair: Entity.Pair, touch: bool, use: bool, away: bool }{
        .{ .pair = .{ .key = "spawnflags", .value = "0" }, .touch = true, .use = true, .away = true },
        .{ .pair = .{ .key = "spawnflags", .value = "256" }, .touch = false, .use = true, .away = true },
        .{ .pair = .{ .key = "spawnflags", .value = "16" }, .touch = true, .use = true, .away = false },
        .{ .pair = .{ .key = "targetname", .value = "gate" }, .touch = false, .use = false, .away = true },
    };
    for (cases) |case| {
        const mover = (try of(arena, .{ .pairs = &(door_pairs ++ .{case.pair}) }, test_model, &.{})).?;
        try testing.expectEqual(case.touch, mover.properties.get("opens_on_touch").?.bool);
        try testing.expectEqual(case.use, mover.properties.get("opens_on_use").?.bool);
        try testing.expectEqual(case.away, mover.properties.get("swings_away").?.bool);
    }
}

test "a button goes in as far as it is thick less its lip, comes back unless it stays or takes turns, and keeps its links" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const class: Entity.Pair = .{ .key = "classname", .value = "func_button" };
    const in = (try testMover(arena, &.{ class, .{ .key = "angle", .value = "90" }, .{ .key = "target", .value = "gate" }, .{ .key = "delay", .value = "2" }, .{ .key = "targetname", .value = "" } })).?.properties;
    try expectMove(.{ 0, 0.1, 0 }, .{ .properties = in });
    try testing.expectEqualStrings("door", in.get("class").?.string);
    try testing.expectEqual(1, in.get("wait_seconds").?.float);
    try testing.expectApproxEqAbs(0.1, in.get("travel_seconds").?.float, 1e-6);
    try testing.expect(in.get("opens_on_use").?.bool and !in.get("opens_on_touch").?.bool);
    try testing.expectEqualStrings("gate", in.get("target").?.string);
    try testing.expectEqualStrings("2", in.get("delay").?.string);
    try testing.expectEqual(null, in.get("targetname"));
    const still = (try testMover(arena, &.{ class, .{ .key = "spawnflags", .value = "33" } })).?.properties;
    try testing.expectEqualStrings("elevator", still.get("class").?.string);
    try testing.expectEqual(null, still.get("move"));
    const once = (try testMover(arena, &.{ class, .{ .key = "spawnflags", .value = "289" }, .{ .key = "wait", .value = "-1" } })).?.properties;
    try testing.expectEqualStrings("door", once.get("class").?.string);
    try testing.expectEqual(-1, once.get("wait_seconds").?.float);
    try testing.expect(!once.get("opens_on_use").?.bool and once.get("opens_on_touch").?.bool);
}

test "what only a trigger breaks is a breakable when something but a bomb site is linked to it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const crate: Entity = .{ .pairs = &.{ .{ .key = "classname", .value = "func_breakable" }, .{ .key = "spawnflags", .value = "1" }, .{ .key = "targetname", .value = "crate" } } };
    const others = [_]struct { Entity, bool }{
        .{ .{ .pairs = &.{ .{ .key = "classname", .value = "func_button" }, .{ .key = "target", .value = "crate" } } }, true },
        .{ .{ .pairs = &.{ .{ .key = "classname", .value = "trigger_relay" }, .{ .key = "killtarget", .value = "crate" } } }, true },
        .{ .{ .pairs = &.{ .{ .key = "classname", .value = "multi_manager" }, .{ .key = "crate#1", .value = "2" } } }, true },
        .{ .{ .pairs = &.{ .{ .key = "classname", .value = "func_bomb_target" }, .{ .key = "target", .value = "crate" } } }, false },
        .{ .{ .pairs = &.{ .{ .key = "classname", .value = "func_button" }, .{ .key = "target", .value = "crates" } } }, false },
    };
    for (others) |case| {
        const other, const breaks = case;
        const mover = try of(arena, crate, test_model, &.{ crate, other });
        try testing.expectEqual(breaks, mover != null);
        if (mover) |made| try testing.expect(!made.properties.get("breaks_on_shots").?.bool);
    }
}

test "what nothing breaks, and unbreakable glass, are no breakables" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const vent = (try testMover(arena, &.{ .{ .key = "classname", .value = "func_breakable" }, .{ .key = "health", .value = "15" }, .{ .key = "material", .value = "2" } })).?;
    try testing.expectEqual(15, vent.properties.get("health").?.float);
    try testing.expectEqual(null, try testMover(arena, &.{ .{ .key = "classname", .value = "func_breakable" }, .{ .key = "spawnflags", .value = "1" } }));
    try testing.expectEqual(null, try testMover(arena, &.{ .{ .key = "classname", .value = "func_breakable" }, .{ .key = "material", .value = "7" } }));
}
