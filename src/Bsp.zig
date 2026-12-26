//! A GoldSrc map file (`.bsp` version 30), the format of Half-Life and
//! Counter-Strike 1.6. Every reference inside the file is checked as it is
//! followed, so a damaged file gives `error.BadMap`.

const std = @import("std");

const Bsp = @This();

pub const Error = error{ BadMap, UnsupportedMap };

const version = 30;

/// The file's sections, in its order.
const Section = enum { entities, planes, textures, vertices, visibility, nodes, texture_placements, faces, lighting, clip_nodes, leaves, leaf_faces, edges, face_edges, models };

const SectionRange = extern struct { offset: u32, len: u32 };

const Header = extern struct { version: u32, sections: [std.enums.values(Section).len]SectionRange };

pub const Plane = extern struct { normal: [3]f32, distance: f32, kind: i32 };

/// How a face's texture lies: texel coordinates are `dot(position, axis.xyz) + axis.w`.
pub const TexturePlacement = extern struct { axes: [2][4]f32, texture: u32, flags: u32 };

pub const Face = extern struct {
    plane: u16,
    /// Not 0 when the face looks against its plane's normal.
    behind_plane: u16,
    first_edge: u32,
    edge_count: u16,
    texture_placement: u16,
    /// The light styles its lightmaps are for, one lightmap each; `no_style` for none.
    styles: [4]u8,
    /// Where its lightmaps start in `lighting`; `no_light` for none.
    light_offset: u32,
};

pub const no_style = 255;
pub const no_light = std.math.maxInt(u32);

/// Splits space at a plane: the first child is in front of it. A child below 0 is
/// leaf `-(child + 1)`.
pub const Node = extern struct { plane: u32, children: [2]i16, low: [3]i16, high: [3]i16, first_face: u16, face_count: u16 };

/// As `Node`, for where a player's middle may be; a child below 0 is what is there.
pub const ClipNode = extern struct { plane: u32, children: [2]i16 };

pub const Leaf = extern struct { contents: i32, visibility: i32, low: [3]i16, high: [3]i16, first_face: u16, face_count: u16, ambient: [4]u8 };

/// Whether nobody can be in a leaf of `contents`: solid, or the sky.
pub fn isSolid(contents: i32) bool {
    return contents == -2 or contents == -6;
}

const Edge = extern struct { vertices: [2]u16 };

/// The world (model 0), or a brush entity's own part of the map.
pub const Model = extern struct {
    low: [3]f32,
    high: [3]f32,
    origin: [3]f32,
    head_nodes: [4]i32,
    visible_leaves: i32,
    first_face: u32,
    face_count: u32,
};

/// The map's `entities` section as text.
entities: []const u8,
planes: []align(1) const Plane,
/// The section of textures; read with `textureCount` and `texture`.
textures: []const u8,
vertices: []align(1) const [3]f32,
texture_placements: []align(1) const TexturePlacement,
faces: []align(1) const Face,
/// Lightmaps, three bytes a texel.
lighting: []const u8,
nodes: []align(1) const Node,
clip_nodes: []align(1) const ClipNode,
leaves: []align(1) const Leaf,
edges: []align(1) const Edge,
face_edges: []align(1) const i32,
models: []align(1) const Model,

/// Reads the map in `bytes`, which it borrows.
pub fn parse(bytes: []const u8) Error!Bsp {
    if (bytes.len < @sizeOf(Header)) return error.BadMap;
    const header: *align(1) const Header = @ptrCast(bytes.ptr);
    if (header.version != version) return error.UnsupportedMap;
    const bsp: Bsp = .{
        .entities = std.mem.sliceTo(try section(bytes, header, .entities), 0),
        .planes = try sectionOf(Plane, bytes, header, .planes),
        .textures = try section(bytes, header, .textures),
        .vertices = try sectionOf([3]f32, bytes, header, .vertices),
        .texture_placements = try sectionOf(TexturePlacement, bytes, header, .texture_placements),
        .faces = try sectionOf(Face, bytes, header, .faces),
        .lighting = try section(bytes, header, .lighting),
        .nodes = try sectionOf(Node, bytes, header, .nodes),
        .clip_nodes = try sectionOf(ClipNode, bytes, header, .clip_nodes),
        .leaves = try sectionOf(Leaf, bytes, header, .leaves),
        .edges = try sectionOf(Edge, bytes, header, .edges),
        .face_edges = try sectionOf(i32, bytes, header, .face_edges),
        .models = try sectionOf(Model, bytes, header, .models),
    };
    if (bsp.models.len == 0) return error.BadMap;
    return bsp;
}

fn section(bytes: []const u8, header: *align(1) const Header, which: Section) Error![]const u8 {
    const range = header.sections[@backingInt(which)];
    return part(bytes, range.offset, range.len);
}

fn sectionOf(comptime T: type, bytes: []const u8, header: *align(1) const Header, which: Section) Error![]align(1) const T {
    const raw = try section(bytes, header, which);
    if (raw.len % @sizeOf(T) != 0) return error.BadMap;
    return std.mem.bytesAsSlice(T, raw);
}

/// `len` bytes of `bytes` from `offset` on.
fn part(bytes: []const u8, offset: u64, len: u64) Error![]const u8 {
    if (offset + len > bytes.len) return error.BadMap;
    return bytes[@intCast(offset)..][0..@intCast(len)];
}

/// The item of `items` that another part of the file names by `index`.
pub fn at(items: anytype, index: usize) Error!std.meta.Elem(@TypeOf(items)) {
    return if (index < items.len) items[index] else error.BadMap;
}

pub fn modelFaces(bsp: Bsp, model: Model) Error![]align(1) const Face {
    const end = @as(u64, model.first_face) + model.face_count;
    if (end > bsp.faces.len) return error.BadMap;
    return bsp.faces[model.first_face..@intCast(end)];
}

/// Which way `face` looks, of length 1.
pub fn faceNormal(bsp: Bsp, face: Face) Error![3]f32 {
    const normal = (try at(bsp.planes, face.plane)).normal;
    return if (face.behind_plane == 0) normal else .{ -normal[0], -normal[1], -normal[2] };
}

/// `face`'s corners in order round its edge. Owned by the caller.
pub fn faceCorners(bsp: Bsp, allocator: std.mem.Allocator, face: Face) (Error || error{OutOfMemory})![][3]f32 {
    if (face.edge_count < 3) return error.BadMap;
    const corners = try allocator.alloc([3]f32, face.edge_count);
    errdefer allocator.free(corners);
    for (corners, 0..) |*corner, i| {
        // A negative edge is walked from its end to its start.
        const edge = try at(bsp.face_edges, @as(usize, face.first_edge) + i);
        const vertices = (try at(bsp.edges, @abs(edge))).vertices;
        corner.* = try at(bsp.vertices, vertices[if (edge < 0) 1 else 0]);
    }
    return corners;
}

pub fn textureCount(bsp: Bsp) usize {
    if (bsp.textures.len < 4) return 0;
    return std.mem.readInt(u32, bsp.textures[0..4], .little);
}

/// Texture `index`'s data, in the layout of `miptex.zig`, running on to the
/// end of its section; null for one the map's compiler left out.
pub fn texture(bsp: Bsp, index: usize) Error!?[]const u8 {
    if (index >= bsp.textureCount()) return error.BadMap;
    const entry = try part(bsp.textures, 4 + 4 * @as(u64, index), 4);
    const offset = std.mem.readInt(u32, entry[0..4], .little);
    if (offset == std.math.maxInt(u32)) return null;
    return try part(bsp.textures, offset, bsp.textures.len -| offset);
}

const testing = std.testing;
const test_map = @import("test_map.zig");

test "a map cut short anywhere is refused, never read past its end" {
    const bytes = try test_map.build(testing.allocator, .{});
    defer testing.allocator.free(bytes);
    _ = try parse(bytes);
    for (0..bytes.len) |len| {
        const cut = try testing.allocator.dupe(u8, bytes[0..len]);
        defer testing.allocator.free(cut);
        try testing.expectError(error.BadMap, parse(cut));
    }
}

test "references out of range are refused" {
    const bytes = try test_map.build(testing.allocator, .{});
    defer testing.allocator.free(bytes);
    const bsp = try parse(bytes);
    var face = bsp.faces[0];
    face.first_edge = std.math.maxInt(u32);
    try testing.expectError(error.BadMap, bsp.faceCorners(testing.allocator, face));
    face = bsp.faces[0];
    face.plane = 9;
    try testing.expectError(error.BadMap, bsp.faceNormal(face));
    try testing.expectError(error.BadMap, bsp.texture(9));
}
