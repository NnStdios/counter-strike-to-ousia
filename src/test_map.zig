//! Makes small GoldSrc maps and textures for the tests, as the real ones are Valve's.

const std = @import("std");
const Bsp = @import("Bsp.zig");

pub const Options = struct {
    entities: []const u8 = "{ \"classname\" \"worldspawn\" }",
    texture_name: []const u8 = "wall",
    /// Whether the map holds its texture, or leaves it to a `.wad` file.
    has_texels: bool = true,
    /// Bytes of light: one lightmap of 3 by 3 texels.
    light_len: usize = 3 * 3 * 3,
    /// What each of them is.
    light: u8 = 100,
};

/// The texel of `texture` that is a hole.
pub const hole_texel = 5;

/// A map of one 32 by 32 unit floor facing up, which is the world and model 1
/// too. Owned by the caller.
pub fn build(gpa: std.mem.Allocator, options: Options) ![]u8 {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const planes = [_]Bsp.Plane{.{ .normal = .{ 0, 0, 1 }, .distance = 0, .kind = 2 }};
    // Clockwise from above, as GoldSrc's faces go.
    const vertices = [_][3]f32{ .{ 0, 0, 0 }, .{ 0, 32, 0 }, .{ 32, 32, 0 }, .{ 32, 0, 0 } };
    const edges = [_][2]u16{ .{ 0, 0 }, .{ 0, 1 }, .{ 2, 1 }, .{ 2, 3 }, .{ 3, 0 } };
    const face_edges = [_]i32{ 1, -2, 3, 4 };
    const placements = [_]Bsp.TexturePlacement{.{ .axes = .{ .{ 1, 0, 0, 0 }, .{ 0, -1, 0, 0 } }, .texture = 0, .flags = 0 }};
    const faces = [_]Bsp.Face{.{ .plane = 0, .behind_plane = 0, .first_edge = 0, .edge_count = 4, .texture_placement = 0, .styles = .{ 0, 255, 255, 255 }, .light_offset = 0 }};
    const model: Bsp.Model = .{ .low = @splat(0), .high = .{ 32, 32, 0 }, .origin = @splat(0), .head_nodes = @splat(0), .visible_leaves = 0, .first_face = 0, .face_count = 1 };
    const models = [_]Bsp.Model{ model, model };

    var texels = try texture(arena, options.texture_name, 16, 16);
    if (!options.has_texels) {
        texels = texels[0..40];
        @memset(texels[24..40], 0);
    }
    const textures = try std.mem.concat(arena, u8, &.{ &std.mem.toBytes([2]u32{ 1, 8 }), texels });
    const light = try arena.alloc(u8, options.light_len);
    @memset(light, options.light);

    // In the order of the file's sections; those the importer does not read are empty.
    const sections = [15][]const u8{
        options.entities,             std.mem.asBytes(&planes),     textures,                 std.mem.asBytes(&vertices), "", "",
        std.mem.asBytes(&placements), std.mem.asBytes(&faces),      light,                    "",                         "", "",
        std.mem.asBytes(&edges),      std.mem.asBytes(&face_edges), std.mem.asBytes(&models),
    };
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, &std.mem.toBytes(@as(u32, 30)));
    var offset: u32 = 4 + 8 * sections.len;
    for (sections) |section| {
        try out.appendSlice(gpa, &std.mem.toBytes([2]u32{ offset, @intCast(section.len) }));
        offset += @intCast(section.len);
    }
    for (sections) |section| try out.appendSlice(gpa, section);
    return out.toOwnedSlice(gpa);
}

/// A texture of palette entry 1, `hole_texel` being 255. Owned by the caller.
pub fn texture(gpa: std.mem.Allocator, name: []const u8, width: u32, height: u32) ![]u8 {
    const header_len = 40;
    var name_field: [16]u8 = @splat(0);
    @memcpy(name_field[0..name.len], name);
    const count = width * height;
    var copies: [4]u32 = undefined;
    var offset: u32 = header_len;
    for (&copies, 0..) |*copy, level| {
        copy.* = offset;
        offset += count >> @intCast(2 * level);
    }
    const bytes = try gpa.alloc(u8, offset + 2 + 256 * 3);
    @memcpy(bytes[0..16], &name_field);
    @memcpy(bytes[16..24], &std.mem.toBytes([2]u32{ width, height }));
    @memcpy(bytes[24..40], &std.mem.toBytes(copies));
    @memset(bytes[header_len..offset], 1);
    bytes[header_len + hole_texel] = 255;
    std.mem.writeInt(u16, bytes[offset..][0..2], 256, .little);
    for (bytes[offset + 2 ..], 0..) |*channel, i| channel.* = @truncate(i * 40);
    return bytes;
}
