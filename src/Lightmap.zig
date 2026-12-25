//! The one image the lightmaps of a map's faces are gathered in. Add every
//! face's block, then `finish`, then ask where each block's texels went.

const std = @import("std");

const Lightmap = @This();

/// Blocks are placed on a grid of this many texels, the size texture
/// compression works in, so it never mixes the light of two faces.
const grid = 4;
/// Copies of a block's edge around it, for reading it smoothly.
const border = 1;
const width_min = 256;

pub const Block = struct {
    width: u32,
    height: u32,
    /// Rows of sRGB. Must live until `finish`.
    texels: []const [3]u8,
    /// Set by `finish`: its first texel in the image.
    x: u32 = 0,
    y: u32 = 0,

    fn outerWidth(block: Block) u32 {
        return std.mem.alignForward(u32, block.width + 2 * border, grid);
    }

    fn outerHeight(block: Block) u32 {
        return std.mem.alignForward(u32, block.height + 2 * border, grid);
    }
};

blocks: std.ArrayList(Block) = .empty,
width: u32 = 0,
height: u32 = 0,

/// Adds a block and returns its index.
pub fn add(lightmap: *Lightmap, arena: std.mem.Allocator, block: Block) error{OutOfMemory}!usize {
    std.debug.assert(block.texels.len == @as(usize, block.width) * block.height);
    try lightmap.blocks.append(arena, block);
    return lightmap.blocks.items.len - 1;
}

/// Places every block and returns the image's texels, `width` to a row.
pub fn finish(lightmap: *Lightmap, arena: std.mem.Allocator) error{OutOfMemory}![]const [3]u8 {
    const blocks = lightmap.blocks.items;
    const order = try arena.alloc(usize, blocks.len);
    for (order, 0..) |*index, i| index.* = i;
    std.mem.sort(usize, order, @as([]const Block, blocks), tallerFirst);

    var area: u64 = 0;
    for (blocks) |block| area += @as(u64, block.outerWidth()) * block.outerHeight();
    lightmap.width = width_min;
    while (@as(u64, lightmap.width) * lightmap.width < area) lightmap.width *= 2;

    // Rows of blocks of about one height each.
    var x: u32 = 0;
    var y: u32 = 0;
    var row_height: u32 = 0;
    for (order) |index| {
        const block = &blocks[index];
        if (x + block.outerWidth() > lightmap.width) {
            x = 0;
            y += row_height;
            row_height = 0;
        }
        block.x = x + border;
        block.y = y + border;
        x += block.outerWidth();
        row_height = @max(row_height, block.outerHeight());
    }
    lightmap.height = @max(y + row_height, grid);

    const image = try arena.alloc([3]u8, @as(usize, lightmap.width) * lightmap.height);
    @memset(image, @splat(0));
    for (blocks) |block| lightmap.draw(image, block);
    return image;
}

/// Where a point of block `index` is in the image, 0 to 1 from the top left;
/// `point` is in the block's texels, whole numbers being their middles.
pub fn uv(lightmap: *const Lightmap, index: usize, point: [2]f32) [2]f32 {
    const block = lightmap.blocks.items[index];
    return .{
        (@as(f32, @floatFromInt(block.x)) + point[0] + 0.5) / @as(f32, @floatFromInt(lightmap.width)),
        (@as(f32, @floatFromInt(block.y)) + point[1] + 0.5) / @as(f32, @floatFromInt(lightmap.height)),
    };
}

fn tallerFirst(blocks: []const Block, a: usize, b: usize) bool {
    const ha = blocks[a].outerHeight();
    const hb = blocks[b].outerHeight();
    return if (ha != hb) ha > hb else a < b;
}

/// Draws `block` and carries its edges on to the end of its place.
fn draw(lightmap: *const Lightmap, image: [][3]u8, block: Block) void {
    for (0..block.outerHeight()) |row| {
        const from_row = std.math.clamp(row, border, block.height + border - 1) - border;
        const to = image[(block.y - border + row) * lightmap.width + block.x - border ..][0..block.outerWidth()];
        for (to, 0..) |*texel, column| {
            texel.* = block.texels[from_row * block.width + std.math.clamp(column, border, block.width + border - 1) - border];
        }
    }
}

const testing = std.testing;

test "blocks keep their texels, edges carried on, and never overlap" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var lightmap: Lightmap = .{};
    var random: std.Random.DefaultPrng = .init(1);
    for (0..400) |i| {
        const width = random.random().intRangeAtMost(u32, 1, 17);
        const height = random.random().intRangeAtMost(u32, 1, 17);
        const texels = try a.alloc([3]u8, width * height);
        for (texels, 0..) |*texel, t| texel.* = .{ @truncate(i), @intCast(i >> 8), @truncate(t) };
        _ = try lightmap.add(a, .{ .width = width, .height = height, .texels = texels });
    }
    const image = try lightmap.finish(a);
    for (lightmap.blocks.items, 0..) |block, i| {
        for (0..block.height + 2 * border) |row| for (0..block.width + 2 * border) |column| {
            const texel = image[(block.y - border + row) * lightmap.width + block.x - border + column];
            try testing.expectEqual([2]u8{ @truncate(i), @intCast(i >> 8) }, texel[0..2].*);
            const inside_row = std.math.clamp(row, 1, block.height) - 1;
            const inside_column = std.math.clamp(column, 1, block.width) - 1;
            try testing.expectEqual(@as(u8, @truncate(inside_row * block.width + inside_column)), texel[2]);
        };
    }
}

test "a map without light has an image all the same" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var lightmap: Lightmap = .{};
    try testing.expectEqual(width_min * grid, (try lightmap.finish(arena.allocator())).len);
}
