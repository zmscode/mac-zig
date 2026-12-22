//! The generated Metal and QuartzCore wrappers: that all of them compile,
//! and that a GPU does what it is told through them.
//!
//! R8 exception: the tests of generated code MAY reflect on it, because naming each of its
//! thousands of declarations is not practical. That MUST NOT be used outside a test.

const std = @import("std");
const objc = @import("../objc/objc.zig");
const foundation = @import("../foundation/foundation.zig");
const metal = @import("metal.zig");
const TextureDescriptor = metal.TextureDescriptor;
const generated = @import("generated.zig");

test "every generated method compiles" {
    @setEvalBranchQuota(1_000_000);
    inline for (@typeInfo(generated).@"struct".decl_names) |name| {
        const T = @field(generated, name);
        if (@TypeOf(T) == type and @typeInfo(T) == .@"struct" and
            (@hasDecl(T, "class_name") or @hasDecl(T, "protocol_name")))
        {
            inline for (@typeInfo(T).@"struct".decl_names) |decl| {
                const member = @field(T, decl);
                const info = @typeInfo(@TypeOf(member));
                if (info == .@"fn" and !info.@"fn".is_generic) std.mem.doNotOptimizeAway(&member);
            }
            inline for (@typeInfo(T.signatures).@"struct".decl_names) |decl| {
                std.debug.assert(@typeInfo(@field(T.signatures, decl)) == .@"fn");
            }
        }
    }
}

const shader =
    \\#include <metal_stdlib>
    \\using namespace metal;
    \\
    \\// The lower-left half of the target: a right triangle on the diagonal.
    \\vertex float4 vertex_main(uint id [[vertex_id]]) {
    \\    const float2 corners[3] = { float2(-1, -1), float2(1, -1), float2(-1, 1) };
    \\    return float4(corners[id], 0, 1);
    \\}
    \\
    \\fragment float4 fragment_main() {
    \\    return float4(1, 0, 0, 1);
    \\}
;

/// A pipeline that fills the triangle above with red. Yours to `release`.
fn trianglePipeline(device: metal.Device) !metal.RenderPipelineState {
    const library = try metal.newLibrary(device, shader, null);
    defer library.release();
    const vertex_fn = metal.function(library, "vertex_main").?;
    defer vertex_fn.release();
    const fragment_fn = metal.function(library, "fragment_main").?;
    defer fragment_fn.release();

    const descriptor = metal.RenderPipelineDescriptor.new();
    defer descriptor.release();
    descriptor.setVertexFunction(vertex_fn);
    descriptor.setFragmentFunction(fragment_fn);
    descriptor.colorAttachments().objectAtIndexedSubscript(0).setPixelFormat(.rgba8_unorm);
    return metal.newRenderPipelineState(device, descriptor, null);
}

test "a triangle, rendered offscreen and read back" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();

    // R10 exception: this MAY skip without a Metal device, because there is nothing to run it on.
    // It runs on any Mac with a GPU; only a virtual machine without one skips it.
    const device = metal.createSystemDefaultDevice() orelse return error.SkipZigTest;
    defer device.release();

    const size = 8;
    const pipeline = try trianglePipeline(device);
    defer pipeline.release();

    // Managed storage, synchronised back after drawing: readable from the
    // CPU on Apple silicon and on Intel GPUs alike.
    const texture_descriptor =
        TextureDescriptor.texture2DDescriptorWithPixelFormatWidthHeightMipmapped(
            .rgba8_unorm,
            size,
            size,
            false,
        );
    texture_descriptor.setUsage(.{ .render_target = true });
    texture_descriptor.setStorageMode(.managed);
    const target = device.newTextureWithDescriptor(texture_descriptor).?;
    defer target.release();

    const pass = metal.RenderPassDescriptor.renderPassDescriptor();
    const attachment = pass.colorAttachments().objectAtIndexedSubscript(0);
    attachment.setTexture(target);
    attachment.setLoadAction(.clear);
    attachment.setClearColor(metal.clearColor(0, 0, 1, 1));
    attachment.setStoreAction(.store);

    const queue = device.newCommandQueue().?;
    defer queue.release();
    const commands = queue.commandBuffer().?;

    const encoder = commands.renderCommandEncoderWithDescriptor(pass).?;
    encoder.setRenderPipelineState(pipeline);
    // C arrays, as slices' pointers: a one-viewport array covering the
    // target, and a texture slot deliberately left empty.
    const viewports = [_]metal.Viewport{.{
        .origin_x = 0,
        .origin_y = 0,
        .width = size,
        .height = size,
        .znear = 0,
        .zfar = 1,
    }};
    encoder.setViewportsCount(&viewports, viewports.len);
    const textures = [_]objc.Nullable(metal.Texture){.none};
    encoder.setFragmentTexturesWithRange(&textures, .{ .location = 0, .length = textures.len });
    encoder.drawPrimitivesVertexStartVertexCount(.triangle, 0, 3);
    encoder.endEncoding(); // MTLCommandEncoder's, inherited

    const blit = commands.blitCommandEncoder().?;
    blit.synchronizeResource(target.into(metal.Resource));
    blit.endEncoding();

    commands.commit();
    commands.waitUntilCompleted();
    try std.testing.expectEqual(generated.CommandBufferStatus.completed, commands.status());

    var pixels: [size * size][4]u8 = undefined;
    target.getBytesBytesPerRowFromRegionMipmapLevel(&pixels, size * 4, .{
        .origin = .{ .x = 0, .y = 0, .z = 0 },
        .size = .{ .width = size, .height = size, .depth = 1 },
    }, 0);

    // Row 0 is the top. Bottom left is inside the triangle, top right is not.
    try std.testing.expectEqual([4]u8{ 255, 0, 0, 255 }, pixels[(size - 1) * size + 0]);
    try std.testing.expectEqual([4]u8{ 0, 0, 255, 255 }, pixels[0 * size + (size - 1)]);
}

test "a shader that does not compile is an error with the compiler's message" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();

    // R10 exception: this MAY skip without a Metal device, because there is nothing to run it on.
    // It runs on any Mac with a GPU; only a virtual machine without one skips it.
    const device = metal.createSystemDefaultDevice() orelse return error.SkipZigTest;
    defer device.release();

    var details: foundation.ErrorObject = undefined;
    try std.testing.expectError(
        error.Failed,
        metal.newLibrary(device, "this is not metal", &details),
    );
    defer details.deinit();
    const message = try details.localizedDescription().toOwnedSlice(std.testing.allocator);
    defer std.testing.allocator.free(message);
    try std.testing.expect(message.len > 0);
}

// -- IOSurface: one buffer, three views of it ------------------------------

const iosurface = @import("../iosurface/iosurface.zig");

/// Has the GPU clear all of `texture` to red, and waits for it.
fn clearToRed(device: metal.Device, texture: metal.Texture) void {
    const queue = device.newCommandQueue().?;
    defer queue.release();
    const commands = queue.commandBuffer().?;
    const pass = metal.RenderPassDescriptor.renderPassDescriptor();
    const color = pass.colorAttachments().objectAtIndexedSubscript(0);
    color.setTexture(texture);
    color.setLoadAction(.clear);
    color.setClearColor(metal.clearColor(1, 0, 0, 1));
    color.setStoreAction(.store);
    commands.renderCommandEncoderWithDescriptor(pass).?.endEncoding();
    commands.commit();
    commands.waitUntilCompleted();
}

test "an IOSurface shared between cg, Metal and a layer, without copies" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();

    // R10 exception: this MAY skip without a Metal device, because there is nothing to run it on.
    // It runs on any Mac with a GPU; only a virtual machine without one skips it.
    const device = metal.createSystemDefaultDevice() orelse return error.SkipZigTest;
    defer device.release();

    const size = 16;
    const surface = try iosurface.Surface.init(
        .{ .width = size, .height = size, .name = "mac-zig interop" },
    );
    defer surface.deinit();

    // 1. The CPU draws: the left half green, through CoreGraphics.
    {
        const locked = try surface.lock(.{});
        defer locked.unlock();
        const ctx = try locked.initContext();
        defer ctx.deinit();
        ctx.setFillColor(.rgb(0, 1, 0));
        ctx.fillRect(.init(0, 0, size / 2, size));
    }

    // 2. The GPU sees it: a texture over the same memory.
    const descriptor =
        TextureDescriptor.texture2DDescriptorWithPixelFormatWidthHeightMipmapped(
            .bgra8_unorm,
            size,
            size,
            false,
        );
    descriptor.setUsage(.{ .shader_read = true, .render_target = true });
    descriptor.setStorageMode(.managed);
    const texture = device.newTextureWithDescriptorIosurfacePlane(descriptor, surface, 0).?;
    defer texture.release();
    try std.testing.expectEqual(surface.id(), texture.iosurface().?.id());

    var pixel: [4]u8 = undefined;
    const region: metal.Region = .{
        .origin = .{ .x = 2, .y = 8, .z = 0 },
        .size = .{ .width = 1, .height = 1, .depth = 1 },
    };
    texture.getBytesBytesPerRowFromRegionMipmapLevel(&pixel, 4, region, 0);
    try std.testing.expectEqual([4]u8{ 0, 255, 0, 255 }, pixel); // B, G, R, A

    // 3. The GPU draws: clears the whole texture to red.
    clearToRed(device, texture);

    // 4. The CPU sees the GPU's work, through the surface.
    {
        const locked = try surface.lock(.{ .read_only = true });
        defer locked.unlock();
        try std.testing.expectEqualSlices(u8, &.{ 0, 0, 255, 255 }, locked.row(8)[2 * 4 ..][0..4]);
    }

    // 5. And a layer can show it: an IOSurface is its own Objective-C object.
    const layer = metal.Layer.new();
    defer layer.release();
    layer.setContents(objc.Object.fromCf(surface));
    try std.testing.expect(layer.contents().?.value == objc.Object.fromCf(surface).value);
}

// -- blocks the SDK calls back ---------------------------------------------

const dispatch = @import("../dispatch/dispatch.zig");

test "a completion handler: a typed block, copied by Metal and called from its thread" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();

    // R10 exception: this MAY skip without a Metal device, because there is nothing to run it on.
    // It runs on any Mac with a GPU; only a virtual machine without one skips it.
    const device = metal.createSystemDefaultDevice() orelse return error.SkipZigTest;
    defer device.release();
    const queue = device.newCommandQueue().?;
    defer queue.release();

    const Done = objc.Block(struct {
        done: *dispatch.Semaphore,
        status: *std.atomic.Value(u64),
    }, fn (metal.CommandBuffer) void);

    var semaphore: dispatch.Semaphore = .init(0);
    defer semaphore.deinit();
    var status: std.atomic.Value(u64) = .init(0);

    var handler = Done.init(.{ .done = &semaphore, .status = &status }, struct {
        fn body(captures: *const Done.Captures, commands: metal.CommandBuffer) void {
            captures.status.store(@backingInt(commands.status()), .release);
            captures.done.signal();
        }
    }.body);

    const commands = queue.commandBuffer().?;
    // `addCompletedHandler` takes a BlockRef(fn (CommandBuffer) void); a
    // block of any other signature would not compile.
    commands.addCompletedHandler(handler.ref());
    commands.commit();

    try std.testing.expect(semaphore.wait(5));
    try std.testing.expectEqual(
        @backingInt(generated.CommandBufferStatus.completed),
        status.load(.acquire),
    );
}

test "every generated constant and function compiles" {
    @setEvalBranchQuota(1_000_000);
    var compiled: usize = 0;
    inline for (@typeInfo(generated).@"struct".decl_names) |name| {
        const member = @field(generated, name);
        const info = @typeInfo(@TypeOf(member));
        if (info == .@"fn" and !info.@"fn".is_generic) {
            std.mem.doNotOptimizeAway(&member);
            compiled += 1;
        }
    }
    try std.testing.expect(compiled > 0);
}

test "QuartzCore's constants and functions, called" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    try std.testing.expect(metal.all.currentMediaTime() > 0);
    try std.testing.expect(metal.all.gravityTopLeft().eql(.literal("topLeft")));
    const scale = metal.all.transform3DMakeScale(2, 3, 4);
    try std.testing.expectEqual(@as(f64, 3), scale.m22);
}

test "an asynchronous API, waited on with std.Io" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();

    // R10 exception: this MAY skip without a Metal device, because there is nothing to run it on.
    // It runs on any Mac with a GPU; only a virtual machine without one skips it.
    const device = metal.createSystemDefaultDevice() orelse return error.SkipZigTest;
    defer device.release();

    const Compiled = objc.Completion(fn (?metal.Library, ?foundation.ErrorObject) void);

    // Compiles on Metal's own threads; `wait` is an ordinary Io wait.
    {
        // R3 exception: this test MAY use a global allocator, because the handler may free the
        // state on its own thread, which `std.testing.allocator` does not allow. The test MUST free
        // what it allocates.
        var done = try Compiled.init(std.heap.smp_allocator, std.testing.io);
        defer done.deinit();
        const text = try foundation.String.init(shader);
        defer text.deinit();
        device.newLibraryWithSourceOptionsCompletionHandler(text, null, done.handler());

        const library = try foundation.valueOrError(try done.wait(), null);
        const vertex_fn = metal.function(library, "vertex_main").?;
        defer vertex_fn.release();
        try std.testing.expect(vertex_fn.name().eql(.literal("vertex_main")));
    }

    // And a compile error comes back as a Zig error, with the NSError.
    {
        // R3 exception: this test MAY use a global allocator, because the handler may free the
        // state on its own thread, which `std.testing.allocator` does not allow. The test MUST free
        // what it allocates.
        var done = try Compiled.init(std.heap.smp_allocator, std.testing.io);
        defer done.deinit();
        device.newLibraryWithSourceOptionsCompletionHandler(
            .literal("not metal"),
            null,
            done.handler(),
        );

        var details: foundation.ErrorObject = undefined;
        try std.testing.expectError(
            error.Failed,
            foundation.valueOrError(try done.wait(), &details),
        );
        defer details.deinit();
        try std.testing.expect(details.localizedDescription().length() > 0);
    }
}

test "a render pass takes a typed stencil attachment" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();

    // R10 exception: this MAY skip without a Metal device, because there is nothing to run it on.
    // It runs on any Mac with a GPU; only a virtual machine without one skips it.
    const device = metal.createSystemDefaultDevice() orelse return error.SkipZigTest;
    defer device.release();

    const descriptor =
        TextureDescriptor.texture2DDescriptorWithPixelFormatWidthHeightMipmapped(
            .stencil8,
            8,
            8,
            false,
        );
    descriptor.setUsage(.{ .render_target = true });
    descriptor.setStorageMode(.private);
    const stencil = device.newTextureWithDescriptor(descriptor).?;
    defer stencil.release();

    const pass = metal.RenderPassDescriptor.renderPassDescriptor();
    const attachment: metal.RenderPassStencilAttachmentDescriptor = pass.stencilAttachment();
    attachment.setTexture(stencil);
    attachment.setLoadAction(.clear);
    attachment.setClearStencil(7);
    attachment.setStoreAction(.dont_care);
    try std.testing.expectEqual(@as(u32, 7), pass.stencilAttachment().clearStencil());
}

test "a buffer's contents as a slice, when they fit" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();

    // R10 exception: this MAY skip without a Metal device, because there is nothing to run it on.
    // It runs on any Mac with a GPU; only a virtual machine without one skips it.
    const device = metal.createSystemDefaultDevice() orelse return error.SkipZigTest;
    defer device.release();
    const buffer = device.newBufferWithLengthOptions(64, .storage_mode_shared).?; // Small.
    defer buffer.release();

    const Vertex = extern struct { x: f32, y: f32, colour: u32, spare: u32 = 0 };
    const vertices = metal.bufferSlice(Vertex, buffer, 4).?; // Exactly as many as fit.
    @memset(vertices, .{ .x = 1, .y = 2, .colour = 0x01020304 });
    const bytes = metal.bufferSlice(u8, buffer, 64).?;
    try std.testing.expectEqualSlices(u8, std.mem.sliceAsBytes(vertices), bytes);
    try std.testing.expectEqual(0, metal.bufferSlice(Vertex, buffer, 0).?.len);

    try std.testing.expectEqual(null, metal.bufferSlice(Vertex, buffer, 5));
    try std.testing.expectEqual(null, metal.bufferSlice(u8, buffer, 65));
    // Too many for their size in bytes to be a number at all.
    try std.testing.expectEqual(null, metal.bufferSlice(Vertex, buffer, std.math.maxInt(usize)));

    const gpu_only: metal.ResourceOptions = .{ .storage_mode_private = true };
    const private = device.newBufferWithLengthOptions(64, gpu_only).?; // Small.
    defer private.release();
    try std.testing.expectEqual(null, metal.bufferSlice(u8, private, 64));
}

test "part of a texture, copied to a buffer" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();

    // R10 exception: this MAY skip without a Metal device, because there is nothing to run it on.
    // It runs on any Mac with a GPU; only a virtual machine without one skips it.
    const device = metal.createSystemDefaultDevice() orelse return error.SkipZigTest;
    defer device.release();
    const queue = device.newCommandQueue().?; // Nothing else is running.
    defer queue.release();

    const descriptor = TextureDescriptor.texture2DDescriptorWithPixelFormatWidthHeightMipmapped(
        .r8_unorm,
        4,
        4,
        true,
    );
    const texture = device.newTextureWithDescriptor(descriptor).?; // Small.
    defer texture.release();
    const source = device.newBufferWithLengthOptions(20, .storage_mode_shared).?; // Small.
    defer source.release();
    const copy = device.newBufferWithLengthOptions(64, .storage_mode_shared).?; // Small.
    defer copy.release();
    for (metal.bufferSlice(u8, source, 20).?, 0..) |*byte, i| byte.* = @intCast(i + 1);
    const copied = metal.bufferSlice(u8, copy, 64).?;
    @memset(copied, 0);

    const commands = queue.commandBuffer().?; // As above.
    const blit = commands.blitCommandEncoder().?; // As above.
    fillLevel(blit, source, 0, texture, 0, 4); // 1 to 16, four to a row.
    fillLevel(blit, source, 16, texture, 1, 2); // 17 to 20, two to a row.
    metal.copyTextureToBuffer(blit, texture, copy, .{ .bytes_per_row = 4 });
    metal.copyTextureToBuffer(blit, texture, copy, .{
        .origin = .{ .x = 1, .y = 2, .z = 0 },
        .offset = 16,
        .bytes_per_row = 8,
    });
    metal.copyTextureToBuffer(blit, texture, copy, .{
        .size = .{ .width = 2, .height = 1, .depth = 1 },
        .offset = 32,
        .bytes_per_row = 4,
    });
    metal.copyTextureToBuffer(blit, texture, copy, .{
        .level = 1,
        .offset = 48,
        .bytes_per_row = 4,
    });
    blit.endEncoding();
    commands.commit();
    commands.waitUntilCompleted();
    try std.testing.expectEqual(generated.CommandBufferStatus.completed, commands.status());

    try std.testing.expectEqualSlices(u8, metal.bufferSlice(u8, source, 16).?, copied[0..16]);
    const rest = [_]u8{ 10, 11, 12, 0, 0, 0, 0, 0, 14, 15, 16, 0 }; // From (1, 2), 8 apart.
    try std.testing.expectEqualSlices(u8, &rest, copied[16..28]);
    try std.testing.expectEqualSlices(u8, &.{ 1, 2, 0, 0, 0 }, copied[32..37]);
    try std.testing.expectEqualSlices(u8, &.{ 17, 18, 0, 0, 19, 20 }, copied[48..54]);
}

/// Fills a level of `texture`, `side` pixels across, with one byte of `source` for each.
fn fillLevel(
    blit: metal.BlitCommandEncoder,
    source: metal.Buffer,
    offset: objc.UInteger,
    texture: metal.Texture,
    level: objc.UInteger,
    side: objc.UInteger,
) void {
    std.debug.assert(offset + side * side <= source.length());
    std.debug.assert(level < texture.mipmapLevelCount());
    const zero: objc.UInteger = 0;
    blit.object.msgSend(void, "copyFromBuffer:sourceOffset:sourceBytesPerRow:" ++
        "sourceBytesPerImage:sourceSize:toTexture:destinationSlice:destinationLevel:" ++
        "destinationOrigin:", .{
        source,
        offset,
        side,
        side * side,
        metal.Size{ .width = side, .height = side, .depth = 1 },
        texture,
        zero,
        level,
        metal.Origin{ .x = 0, .y = 0, .z = 0 },
    });
}
