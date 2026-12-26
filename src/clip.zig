//! The invisible walls that stop only players. A map keeps no trace of them but
//! in the tree of where a player's middle may be, in which every wall is
//! grown by the player's box. What is solid there and not explained by the walls
//! one sees, shrunk by that box again, is them.

const std = @import("std");
const Bsp = @import("Bsp.zig");
const Solid = @import("Solid.zig");

const Allocator = std.mem.Allocator;
const Vec = Solid.Vec;

/// The tree for a crouched player, the smaller of the two, is `Bsp.Model.head_nodes[3]`.
const crouched_tree = 3;
/// Half the size of a crouched player.
const half_extents: Vec = .{ 16, 16, 18 };
/// Space no player can be in, thinner than this, may come from rounding alone.
const unexplained_min = 1.5;
/// Thinner pieces are left out.
const thickness_min = 0.25;
/// How far the space round the map goes on, units.
const margin = 64;

/// The convex solids, in `arena`, that stand for the invisible walls of the world of `bsp`.
pub fn find(arena: Allocator, bsp: Bsp) (Bsp.Error || Allocator.Error)![]const Solid {
    const world = bsp.models[0];
    if (bsp.nodes.len == 0 or bsp.clip_nodes.len == 0) return &.{};
    const low: @Vector(3, f32) = world.low;
    const high: @Vector(3, f32) = world.high;
    const beyond: Vec = @splat(margin);
    const space: Solid = try .box(arena, @as(Vec, low) - beyond, @as(Vec, high) + beyond);
    var seen: Cells = .{};
    try seen.gather(arena, bsp, .{ .seen = world.head_nodes[0] }, space, 0);
    var felt: Cells = .{};
    try felt.gather(arena, bsp, .{ .felt = world.head_nodes[crouched_tree] }, space, 0);

    var unexplained: std.ArrayList(Solid) = .empty;
    // Cutting leaves far more behind than it finds.
    var scratch_state: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer scratch_state.deinit();
    const scratch = scratch_state.allocator();
    for (felt.solid.items) |cell| {
        _ = scratch_state.reset(.retain_capacity);
        for (try without(scratch, cell, seen.solid.items, half_extents, unexplained_min)) |piece| try unexplained.append(arena, try piece.clone(arena));
    }
    var found: std.ArrayList(Solid) = .empty;
    for (felt.solid.items) |cell| {
        if (!isNearAny(cell, unexplained.items, half_extents + half_extents)) continue;
        _ = scratch_state.reset(.retain_capacity);
        // Shrinking what is solid is growing what is empty.
        for (try without(scratch, cell, felt.empty.items, half_extents, thickness_min)) |shrunk| {
            for (try without(scratch, shrunk, seen.solid.items, @splat(0), thickness_min)) |piece| {
                if (try explainsAny(scratch, piece, unexplained.items)) try found.append(arena, try piece.clone(arena));
            }
        }
    }
    return found.items;
}

/// A tree of the map: of what is drawn, or of where a player may be.
const Tree = union(enum) { seen: i32, felt: i32 };

const Cells = struct {
    solid: std.ArrayList(Solid) = .empty,
    empty: std.ArrayList(Solid) = .empty,

    /// Deeper than any tree a compiler makes, so a tree that loops is found out.
    const depth_max = 1024;

    /// Adds the part of `tree` inside `space`.
    fn gather(cells: *Cells, arena: Allocator, bsp: Bsp, tree: Tree, space: Solid, depth: usize) (Bsp.Error || Allocator.Error)!void {
        if (depth > depth_max) return error.BadMap;
        const index = switch (tree) {
            inline else => |index| index,
        };
        if (index < 0) {
            const contents = switch (tree) {
                .seen => (try Bsp.at(bsp.leaves, @intCast(-(index + 1)))).contents,
                .felt => index,
            };
            return (if (Bsp.isSolid(contents)) &cells.solid else &cells.empty).append(arena, space);
        }
        const plane_index: u32, const children = switch (tree) {
            inline else => |_, kind| node: {
                const nodes = if (kind == .seen) bsp.nodes else bsp.clip_nodes;
                const node = try Bsp.at(nodes, @intCast(index));
                break :node .{ node.plane, node.children };
            },
        };
        const from = try Bsp.at(bsp.planes, plane_index);
        const normal: @Vector(3, f32) = from.normal;
        if (@reduce(.And, normal == @as(@Vector(3, f32), @splat(0)))) return error.BadMap;
        const plane: Solid.Plane = .from(normal, from.distance);
        for (children, [_]Solid.Plane{ plane.flipped(), plane }) |child, side| {
            const half = try space.inside(arena, &.{side}, 1e-3) orelse continue;
            try cells.gather(arena, bsp, switch (tree) {
                .seen => .{ .seen = child },
                .felt => .{ .felt = child },
            }, half, depth + 1);
        }
    }
};

/// The pieces of `solid` outside every one of `others`, each grown by `growth`.
fn without(arena: Allocator, solid: Solid, others: []const Solid, growth: Vec, thinnest: f64) Allocator.Error![]const Solid {
    var pieces: std.ArrayList(Solid) = .empty;
    try pieces.append(arena, solid);
    for (others) |other| {
        if (!solid.isNear(other, growth)) continue;
        const cutter = try other.grown(arena, growth);
        var left: std.ArrayList(Solid) = .empty;
        for (pieces.items) |piece| {
            if (piece.isNear(other, growth)) try piece.subtract(arena, cutter, thinnest, &left) else try left.append(arena, piece);
        }
        pieces = left;
        if (pieces.items.len == 0) break;
    }
    return pieces.items;
}

fn isNearAny(solid: Solid, others: []const Solid, growth: Vec) bool {
    return for (others) |other| {
        if (solid.isNear(other, growth)) break true;
    } else false;
}

/// Whether `piece` is why a player cannot be somewhere in `unexplained`.
fn explainsAny(arena: Allocator, piece: Solid, unexplained: []const Solid) Allocator.Error!bool {
    const reach = try piece.grown(arena, half_extents);
    for (unexplained) |space| {
        if (space.isNear(piece, half_extents) and try space.inside(arena, reach, unexplained_min) != null) return true;
    }
    return false;
}

const testing = std.testing;

test "a wall only the player's tree knows is found at its own size, and the floor is not" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    // A floor below z = 0, and an unseen wall 8 units thick from (100, 0, 0) to (108, 200, 64).
    const low = [3]f32{ 100, 0, 0 };
    const high = [3]f32{ 108, 200, 64 };
    const reach = [3]f32{ 16, 16, 18 };
    var planes: [7]Bsp.Plane = undefined;
    planes[0] = .{ .normal = .{ 0, 0, 1 }, .distance = 0, .kind = 2 };
    var clip_nodes: [6]Bsp.ClipNode = undefined;
    // Below the floor's grown top, then outside any side of the grown wall but its bottom.
    planes[1] = .{ .normal = .{ 0, 0, 1 }, .distance = reach[2], .kind = 2 };
    clip_nodes[0] = .{ .plane = 1, .children = .{ 1, -2 } };
    const sides = [_]struct { axis: usize, distance: f32, outside_in_front: bool }{
        .{ .axis = 0, .distance = low[0] - reach[0], .outside_in_front = false },
        .{ .axis = 0, .distance = high[0] + reach[0], .outside_in_front = true },
        .{ .axis = 1, .distance = low[1] - reach[1], .outside_in_front = false },
        .{ .axis = 1, .distance = high[1] + reach[1], .outside_in_front = true },
        .{ .axis = 2, .distance = high[2] + reach[2], .outside_in_front = true },
    };
    for (sides, 1..) |side, i| {
        var normal: [3]f32 = @splat(0);
        normal[side.axis] = 1;
        planes[i + 1] = .{ .normal = normal, .distance = side.distance, .kind = 0 };
        const next: i16 = if (i == sides.len) -2 else @intCast(i + 1);
        clip_nodes[i] = .{ .plane = @intCast(i + 1), .children = if (side.outside_in_front) .{ -1, next } else .{ next, -1 } };
    }
    const model: Bsp.Model = .{ .low = .{ -500, -500, -50 }, .high = .{ 500, 500, 300 }, .origin = @splat(0), .head_nodes = @splat(0), .visible_leaves = 1, .first_face = 0, .face_count = 0 };
    const solid: Bsp.Leaf = .{ .contents = -2, .visibility = -1, .low = @splat(0), .high = @splat(0), .first_face = 0, .face_count = 0, .ambient = @splat(0) };
    var empty = solid;
    empty.contents = -1;
    const found = try find(arena.allocator(), .{
        .entities = "",
        .planes = &planes,
        .textures = "",
        .vertices = &.{},
        .texture_placements = &.{},
        .faces = &.{},
        .lighting = "",
        .nodes = &.{.{ .plane = 0, .children = .{ -2, -1 }, .low = @splat(0), .high = @splat(0), .first_face = 0, .face_count = 0 }},
        .clip_nodes = &clip_nodes,
        .leaves = &.{ solid, empty },
        .edges = &.{},
        .face_edges = &.{},
        .models = &.{model},
    });
    var volume: f64 = 0;
    for (found) |piece| {
        volume += @reduce(.Mul, piece.high - piece.low);
        try testing.expect(@reduce(.And, piece.low > Vec{ 99.9, -0.1, -0.1 }) and @reduce(.And, piece.high < Vec{ 108.1, 200.1, 64.1 }));
    }
    try testing.expectApproxEqAbs(8 * 200 * 64, volume, 1);
}
