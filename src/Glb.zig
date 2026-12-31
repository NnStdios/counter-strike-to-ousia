//! Builds a binary glTF 2.0 file (`.glb`). Everything handed to it must live
//! until `finish`. The types under `json` are the format's own objects, so
//! their fields keep its names.

const std = @import("std");

const Glb = @This();

pub const json = struct {
    pub const Node = struct {
        name: []const u8,
        translation: ?[3]f32 = null,
        rotation: ?[4]f32 = null,
        mesh: ?usize = null,
        extensions: ?struct { KHR_lights_punctual: struct { light: usize } } = null,
        extras: ?std.json.Value = null,
    };

    pub const Material = struct {
        name: []const u8,
        pbrMetallicRoughness: struct {
            baseColorTexture: ?struct { index: usize } = null,
            baseColorFactor: ?[4]f32 = null,
            metallicFactor: f32 = 0,
            roughnessFactor: f32 = 1,
        } = .{},
        emissiveTexture: ?struct { index: usize } = null,
        emissiveFactor: ?[3]f32 = null,
        alphaMode: ?enum { MASK, BLEND } = null,
        extensions: struct {
            KHR_materials_specular: struct { specularFactor: f32 = 0 } = .{},
            KHR_materials_transmission: ?struct { transmissionFactor: f32 } = null,
        } = .{},
        extras: ?std.json.Value = null,
    };

    pub const Light = struct {
        name: []const u8,
        type: enum { directional, point, spot },
        color: [3]f32,
        /// Lux for a directional light, candela for the others.
        intensity: f32,
        spot: ?struct { innerConeAngle: f32, outerConeAngle: f32 } = null,
    };

    const Accessor = struct {
        bufferView: usize,
        componentType: enum(u32) {
            uint = 5125,
            float = 5126,

            pub fn jsonStringify(kind: @This(), writer: anytype) !void {
                try writer.write(@as(u32, @backingInt(kind)));
            }
        },
        count: usize,
        type: enum { SCALAR, VEC2, VEC3 },
        min: ?[3]f32 = null,
        max: ?[3]f32 = null,
    };

    const Primitive = struct {
        attributes: struct { POSITION: usize, NORMAL: usize, TEXCOORD_0: usize, TEXCOORD_1: usize },
        indices: usize,
        material: usize,
    };

    const BufferView = struct { buffer: u32 = 0, byteOffset: usize, byteLength: usize };
};

/// Triangles of one material, counter-clockwise seen from their front.
pub const Triangles = struct {
    material: usize,
    positions: std.ArrayList([3]f32) = .empty,
    normals: std.ArrayList([3]f32) = .empty,
    uvs: std.ArrayList([2]f32) = .empty,
    /// Where each vertex is in the map's lightmap image.
    lightmap_uvs: std.ArrayList([2]f32) = .empty,
    indices: std.ArrayList(u32) = .empty,
};

const Mesh = struct { name: []const u8, primitives: []const json.Primitive };

const file_version = 2;

arena: std.mem.Allocator,
binary: std.ArrayList(u8) = .empty,
views: std.ArrayList(json.BufferView) = .empty,
accessors: std.ArrayList(json.Accessor) = .empty,
images: std.ArrayList(struct { name: []const u8, bufferView: usize, mimeType: []const u8 = "image/png" }) = .empty,
textures: std.ArrayList(struct { source: usize }) = .empty,
materials: std.ArrayList(json.Material) = .empty,
meshes: std.ArrayList(Mesh) = .empty,
lights: std.ArrayList(json.Light) = .empty,
nodes: std.ArrayList(json.Node) = .empty,

/// Adds the PNG file `bytes` and returns its texture's index.
pub fn addImage(glb: *Glb, name: []const u8, bytes: []const u8) error{OutOfMemory}!usize {
    try glb.images.append(glb.arena, .{ .name = name, .bufferView = try glb.addView(bytes) });
    try glb.textures.append(glb.arena, .{ .source = glb.images.items.len - 1 });
    return glb.textures.items.len - 1;
}

/// Adds `material` and returns its index.
pub fn addMaterial(glb: *Glb, material: json.Material) error{OutOfMemory}!usize {
    try glb.materials.append(glb.arena, material);
    return glb.materials.items.len - 1;
}

/// Adds a mesh made of `parts` and returns its index.
pub fn addMesh(glb: *Glb, name: []const u8, parts: []const Triangles) error{OutOfMemory}!usize {
    const primitives = try glb.arena.alloc(json.Primitive, parts.len);
    for (primitives, parts) |*primitive, part| primitive.* = .{
        .attributes = .{
            .POSITION = try glb.addPositions(part.positions.items),
            .NORMAL = try glb.addAccessor([3]f32, part.normals.items),
            .TEXCOORD_0 = try glb.addAccessor([2]f32, part.uvs.items),
            .TEXCOORD_1 = try glb.addAccessor([2]f32, part.lightmap_uvs.items),
        },
        .indices = try glb.addAccessor(u32, part.indices.items),
        .material = part.material,
    };
    try glb.meshes.append(glb.arena, .{ .name = name, .primitives = primitives });
    return glb.meshes.items.len - 1;
}

/// Adds a node, which is part of the scene.
pub fn addNode(glb: *Glb, node: json.Node) error{OutOfMemory}!void {
    try glb.nodes.append(glb.arena, node);
}

/// Adds a light shining down the -Z axis of a node of its own.
pub fn addLight(glb: *Glb, light: json.Light, position: [3]f32, rotation: [4]f32) error{OutOfMemory}!void {
    try glb.lights.append(glb.arena, light);
    try glb.addNode(.{
        .name = light.name,
        .translation = position,
        .rotation = rotation,
        .extensions = .{ .KHR_lights_punctual = .{ .light = glb.lights.items.len - 1 } },
    });
}

/// The finished file; `scene_properties` are the scene's custom properties.
pub fn finish(glb: *Glb, scene_name: []const u8, scene_properties: anytype) error{OutOfMemory}![]const u8 {
    const scene_nodes = try glb.arena.alloc(usize, glb.nodes.items.len);
    for (scene_nodes, 0..) |*node, i| node.* = i;
    const lit = glb.lights.items.len > 0;
    const clear = for (glb.materials.items) |material| {
        if (material.extensions.KHR_materials_transmission != null) break true;
    } else false;
    var used: std.ArrayList([]const u8) = .empty;
    try used.append(glb.arena, "KHR_materials_specular");
    if (clear) try used.append(glb.arena, "KHR_materials_transmission");
    if (lit) try used.append(glb.arena, "KHR_lights_punctual");
    const Lights = struct { KHR_lights_punctual: struct { lights: []const json.Light } };
    // glTF allows no empty lists.
    const text = try std.json.Stringify.valueAlloc(glb.arena, .{
        .asset = .{ .version = "2.0", .generator = "counter-strike-to-ousia" },
        .extensionsUsed = used.items,
        .extensions = @as(?Lights, if (lit) .{ .KHR_lights_punctual = .{ .lights = glb.lights.items } } else null),
        .scene = 0,
        .scenes = .{.{ .name = scene_name, .nodes = scene_nodes, .extras = scene_properties }},
        .nodes = glb.nodes.items,
        .meshes = glb.meshes.items,
        .materials = glb.materials.items,
        .textures = if (glb.textures.items.len > 0) @as(?@TypeOf(glb.textures.items), glb.textures.items) else null,
        .images = if (glb.images.items.len > 0) @as(?@TypeOf(glb.images.items), glb.images.items) else null,
        .accessors = glb.accessors.items,
        .bufferViews = glb.views.items,
        .buffers = .{.{ .byteLength = glb.binary.items.len }},
    }, .{ .emit_null_optional_fields = false });

    const text_len = std.mem.alignForward(usize, text.len, 4);
    const binary_len = std.mem.alignForward(usize, glb.binary.items.len, 4);
    var out: std.ArrayList(u8) = try .initCapacity(glb.arena, 28 + text_len + binary_len);
    out.appendSliceAssumeCapacity("glTF");
    appendInt(&out, file_version);
    appendInt(&out, 28 + text_len + binary_len);
    appendInt(&out, text_len);
    out.appendSliceAssumeCapacity("JSON");
    out.appendSliceAssumeCapacity(text);
    out.appendNTimesAssumeCapacity(' ', text_len - text.len);
    appendInt(&out, binary_len);
    out.appendSliceAssumeCapacity("BIN\x00");
    out.appendSliceAssumeCapacity(glb.binary.items);
    out.appendNTimesAssumeCapacity(0, binary_len - glb.binary.items.len);
    return out.items;
}

fn appendInt(out: *std.ArrayList(u8), value: usize) void {
    out.appendSliceAssumeCapacity(&std.mem.toBytes(std.mem.nativeToLittle(u32, @intCast(value))));
}

fn addView(glb: *Glb, bytes: []const u8) error{OutOfMemory}!usize {
    try glb.binary.appendNTimes(glb.arena, 0, std.mem.alignForward(usize, glb.binary.items.len, 4) - glb.binary.items.len);
    try glb.views.append(glb.arena, .{ .byteOffset = glb.binary.items.len, .byteLength = bytes.len });
    try glb.binary.appendSlice(glb.arena, bytes);
    return glb.views.items.len - 1;
}

fn addAccessor(glb: *Glb, comptime T: type, items: []const T) error{OutOfMemory}!usize {
    try glb.accessors.append(glb.arena, .{
        .bufferView = try glb.addView(std.mem.sliceAsBytes(items)),
        .componentType = if (T == u32) .uint else .float,
        .count = items.len,
        .type = switch (T) {
            u32 => .SCALAR,
            [2]f32 => .VEC2,
            [3]f32 => .VEC3,
            else => @compileError("no accessor for " ++ @typeName(T)),
        },
    });
    return glb.accessors.items.len - 1;
}

/// Positions must say how far they reach.
fn addPositions(glb: *Glb, positions: []const [3]f32) error{OutOfMemory}!usize {
    const index = try glb.addAccessor([3]f32, positions);
    var low = positions[0];
    var high = positions[0];
    for (positions) |position| for (&low, &high, position) |*least, *most, value| {
        least.* = @min(least.*, value);
        most.* = @max(most.*, value);
    };
    glb.accessors.items[index].min = low;
    glb.accessors.items[index].max = high;
    return index;
}
