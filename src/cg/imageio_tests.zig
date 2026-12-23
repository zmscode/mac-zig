//! Orientations: pictures are encoded with one, and read back as stored and upright.

const std = @import("std");
const raw = @import("mac_raw");
const cf = @import("../cf.zig");
const color = @import("color.zig");
const context_mod = @import("context.zig");
const image_mod = @import("image.zig");
const imageio = @import("imageio.zig");

const Context = context_mod.Context;
const Image = image_mod.Image;
const Orientation = imageio.Orientation;

/// The colour of each corner, as seen: top left, top right, bottom left, bottom right.
const Corners = [4]Corner;

const Corner = enum {
    red,
    green,
    blue,
    white,

    fn rgba(self: Corner) [4]u8 {
        return switch (self) {
            .red => .{ 255, 0, 0, 255 },
            .green => .{ 0, 255, 0, 255 },
            .blue => .{ 0, 0, 255, 255 },
            .white => .{ 255, 255, 255, 255 },
        };
    }
};

const stored_corners: Corners = .{ .red, .green, .blue, .white };

/// Each orientation, and the corners that EXIF's description of it gives the upright picture.
const cases = [_]struct { orientation: Orientation, corners: Corners }{
    .{ .orientation = .up, .corners = .{ .red, .green, .blue, .white } },
    .{ .orientation = .up_mirrored, .corners = .{ .green, .red, .white, .blue } },
    .{ .orientation = .down, .corners = .{ .white, .blue, .green, .red } },
    .{ .orientation = .down_mirrored, .corners = .{ .blue, .white, .red, .green } },
    .{ .orientation = .left_mirrored, .corners = .{ .red, .blue, .green, .white } },
    .{ .orientation = .right, .corners = .{ .blue, .red, .white, .green } },
    .{ .orientation = .right_mirrored, .corners = .{ .white, .green, .blue, .red } },
    .{ .orientation = .left, .corners = .{ .green, .white, .red, .blue } },
};

/// A 40x20 picture with a quarter of each colour, which the caller owns.
fn createCorners(space: ?color.ColorSpace) !Image {
    const context: Context = try .initBitmap(.{ .width = 40, .height = 20, .space = space });
    defer context.deinit();
    // The y axis points up, so the top row is the one at 10.
    context.setFillColor(.rgb(1, 0, 0));
    context.fillRect(.init(0, 10, 20, 10));
    context.setFillColor(.rgb(0, 1, 0));
    context.fillRect(.init(20, 10, 20, 10));
    context.setFillColor(.rgb(0, 0, 1));
    context.fillRect(.init(0, 0, 20, 10));
    context.setFillColor(.rgb(1, 1, 1));
    context.fillRect(.init(20, 0, 20, 10));
    return context.createImage();
}

/// The corner pixels of `image`, as sRGB bytes that can be off by `tolerance`.
fn expectCorners(expected: Corners, image: Image, tolerance: u8) !void {
    const context: Context = try .initBitmap(.{
        .width = image.width(),
        .height = image.height(),
        .bitmap_info = .rgba8888,
    });
    defer context.deinit();
    context.drawImage(image.bounds(), image);
    const pixels = context.bitmapData().?; // CoreGraphics made it, so it has data.
    const row_size = context.bitmapBytesPerRow();
    const right = (image.width() - 1) * 4;
    const bottom = (image.height() - 1) * row_size;
    const offsets = [4]usize{ 0, right, bottom, bottom + right };
    for (offsets, expected) |offset, corner| {
        for (pixels[offset..][0..4], corner.rgba()) |actual, wanted| {
            try std.testing.expect(@max(actual, wanted) - @min(actual, wanted) <= tolerance);
        }
    }
}

test "each orientation comes back, and turns the picture upright" {
    const picture = try createCorners(null);
    defer picture.deinit();
    for (cases, 1..) |case, number| {
        try std.testing.expectEqual(number, @backingInt(case.orientation));
        const options: imageio.EncodeOptions = .{ .orientation = case.orientation };
        const encoded = try imageio.encodeImage(picture, .png, options);
        defer encoded.deinit();
        const source: imageio.Source = try .initData(encoded);
        defer source.deinit();
        try std.testing.expectEqual(case.orientation, try source.orientationAt(0));

        const upright = try imageio.decodeUprightImage(encoded);
        defer upright.deinit();
        const swaps = number >= 5;
        try std.testing.expectEqual(swaps, case.orientation.swapsWidthAndHeight());
        try std.testing.expectEqual(@as(usize, if (swaps) 20 else 40), upright.width());
        try std.testing.expectEqual(@as(usize, if (swaps) 40 else 20), upright.height());
        try expectCorners(case.corners, upright, 0);

        // The others leave it as it is stored.
        const stored = try imageio.decodeImage(encoded);
        defer stored.deinit();
        try expectCorners(stored_corners, stored, 0);
        const size = try source.sizeAt(0);
        try std.testing.expectEqual(40, size.width);
        try std.testing.expectEqual(20, size.height);
    }
}

test "an orientation is named as CGImagePropertyOrientation has it" {
    const constants = [_]c_int{
        raw.kCGImagePropertyOrientationUp,
        raw.kCGImagePropertyOrientationUpMirrored,
        raw.kCGImagePropertyOrientationDown,
        raw.kCGImagePropertyOrientationDownMirrored,
        raw.kCGImagePropertyOrientationLeftMirrored,
        raw.kCGImagePropertyOrientationRight,
        raw.kCGImagePropertyOrientationRightMirrored,
        raw.kCGImagePropertyOrientationLeft,
    };
    for (cases, constants) |case, constant| {
        try std.testing.expectEqual(constant, @as(c_int, @intCast(@backingInt(case.orientation))));
    }
}

test "a picture without an orientation comes back unchanged" {
    const picture = try createCorners(null);
    defer picture.deinit();
    const encoded = try imageio.encodeImage(picture, .png, .{});
    defer encoded.deinit();
    const source: imageio.Source = try .initData(encoded);
    defer source.deinit();

    const properties = try source.propertiesAt(0);
    defer properties.deinit();
    try std.testing.expect(properties.getInt(raw.kCGImagePropertyOrientation) == null);
    try std.testing.expectEqual(.up, try source.orientationAt(0));

    const stored = try source.imageAt(0);
    defer stored.deinit();
    const upright = try source.uprightImageAt(0);
    defer upright.deinit();
    try expectSamePixels(stored, upright);
    try expectCorners(stored_corners, upright, 0);
}

fn expectSamePixels(expected: Image, actual: Image) !void {
    try std.testing.expectEqual(expected.width(), actual.width());
    try std.testing.expectEqual(expected.height(), actual.height());
    try std.testing.expectEqual(expected.bitmapInfo(), actual.bitmapInfo());
    try std.testing.expectEqual(expected.bytesPerRow(), actual.bytesPerRow());
    const expected_data = try expected.copyData();
    defer expected_data.deinit();
    const actual_data = try actual.copyData();
    defer actual_data.deinit();
    try std.testing.expectEqualSlices(u8, expected_data.bytes(), actual_data.bytes());
}

test "an orientation that is none of the eight is up" {
    const picture = try createCorners(null);
    defer picture.deinit();
    const encoded = try imageio.encodeImage(picture, .tiff, .{ .orientation = .right });
    defer encoded.deinit();
    const bytes = try std.testing.allocator.dupe(u8, encoded.bytes());
    defer std.testing.allocator.free(bytes);

    // TIFF's entry for it, which no checksum covers: tag 0x0112, a short, one of them, 6.
    const little = [_]u8{ 0x12, 0x01, 3, 0, 1, 0, 0, 0, 6, 0 };
    const big = [_]u8{ 0x01, 0x12, 0, 3, 0, 0, 0, 1, 0, 6 };
    const is_little = std.mem.startsWith(u8, bytes, "II");
    const entry = std.mem.find(u8, bytes, if (is_little) &little else &big).?; // Just written.
    const value = entry + @as(usize, if (is_little) 8 else 9);
    try std.testing.expectEqual(6, bytes[value]);

    for ([_]u8{ 0, 9, 255 }) |wrong| {
        bytes[value] = wrong;
        const data: cf.Data = try .init(bytes);
        defer data.deinit();
        const source: imageio.Source = try .initData(data);
        defer source.deinit();
        try std.testing.expectEqual(.up, try source.orientationAt(0));
        const upright = try source.uprightImageAt(0);
        defer upright.deinit();
        try std.testing.expectEqual(40, upright.width());
        try expectCorners(stored_corners, upright, 0);
    }
}

test "an index that is out of range is an error" {
    const picture = try createCorners(null);
    defer picture.deinit();
    const encoded = try imageio.encodeImage(picture, .png, .{ .orientation = .left });
    defer encoded.deinit();
    const source: imageio.Source = try .initData(encoded);
    defer source.deinit();
    try std.testing.expectError(error.RangeCheck, source.orientationAt(1));
    try std.testing.expectError(error.RangeCheck, source.uprightImageAt(1));
}

test "an orientation is written together with the quality" {
    const picture = try createCorners(null);
    defer picture.deinit();
    var sizes: [2]usize = undefined;
    for ([_]f64{ 0.1, 1 }, &sizes) |quality, *size| {
        const options: imageio.EncodeOptions = .{ .quality = quality, .orientation = .right };
        const encoded = try imageio.encodeImage(picture, .jpeg, options);
        defer encoded.deinit();
        size.* = encoded.bytes().len;
        const source: imageio.Source = try .initData(encoded);
        defer source.deinit();
        try std.testing.expectEqual(.right, try source.orientationAt(0));
        const upright = try source.uprightImageAt(0);
        defer upright.deinit();
        try std.testing.expectEqual(.none_skip_last, upright.alphaInfo()); // Still opaque.
        const jpeg_tolerance = 60; // At a quality of 0.1 the colours are well off.
        try expectCorners(.{ .blue, .red, .white, .green }, upright, jpeg_tolerance);
    }
    try std.testing.expect(sizes[0] < sizes[1]);
}

/// How a picture's pixels are stored, to check that each comes back as it was.
const Format = struct {
    space: color.Name,
    bits_per_component: u32 = 8,
    bytes_per_pixel: u32,
    bitmap_info: image_mod.BitmapInfo,
};

const formats = [_]Format{
    .{ .space = .display_p3, .bytes_per_pixel = 4, .bitmap_info = .rgba8888 },
    .{
        .space = .srgb,
        .bits_per_component = 16,
        .bytes_per_pixel = 8,
        .bitmap_info = .{ .alpha = .premultiplied_last, .byte_order = .little_16 },
    },
    .{
        // Its colours can be brighter than white.
        .space = .extended_srgb,
        .bits_per_component = 32,
        .bytes_per_pixel = 16,
        .bitmap_info = .{
            .alpha = .premultiplied_last,
            .component = .float,
            .byte_order = .little_32,
        },
    },
    .{ .space = .generic_gray_gamma_2_2, .bytes_per_pixel = 1, .bitmap_info = .gray8 },
    .{
        .space = .generic_gray_gamma_2_2,
        .bytes_per_pixel = 2,
        .bitmap_info = .{ .alpha = .premultiplied_last },
    },
    .{
        .space = .generic_gray_gamma_2_2,
        .bits_per_component = 16,
        .bytes_per_pixel = 2,
        .bitmap_info = .{ .alpha = .none, .byte_order = .little_16 },
    },
    // ImageIO's own way of turning a picture makes RGB of this one.
    .{ .space = .generic_cmyk, .bytes_per_pixel = 4, .bitmap_info = .{ .alpha = .none } },
};

/// Odd, and small enough to look at every pixel.
const pattern_width = 7;
const pattern_height = 5;

/// A picture in `format` whose pixels are all different. The caller owns it.
fn createPattern(format: Format) !Image {
    const pixel_count = pattern_width * pattern_height;
    var storage: [pixel_count * 16]u8 = undefined;
    const pixels = storage[0 .. pixel_count * format.bytes_per_pixel];
    if (format.bitmap_info.component == .float) {
        for (0..pixel_count * 4) |index| {
            // Up to 2, in steps that a float holds exactly. The fourth of each is the alpha.
            const step: f32 = @floatFromInt(index % 129);
            const value: f32 = if (index % 4 == 3) 1 else step / 64;
            std.mem.writeInt(u32, pixels[index * 4 ..][0..4], @bitCast(value), .little);
        }
    } else {
        // Rising, so that no colour is more than the alpha after it, as premultiplied ones are.
        for (pixels, 0..) |*byte, index| byte.* = @intCast(index * 255 / pixels.len);
    }
    const provider: image_mod.DataProvider = try .initCopy(pixels);
    defer provider.deinit();
    const space: color.ColorSpace = try .named(format.space);
    defer space.deinit();
    return .init(.{
        .width = pattern_width,
        .height = pattern_height,
        .bits_per_component = format.bits_per_component,
        .bits_per_pixel = format.bytes_per_pixel * 8,
        .bytes_per_row = pattern_width * format.bytes_per_pixel,
        .space = space,
        .bitmap_info = format.bitmap_info,
        .provider = provider,
    });
}

/// Where the stored pixel at `x` and `y`, from the top left, is in the upright picture.
fn uprightPlace(orientation: Orientation, x: usize, y: usize) [2]usize {
    const right = pattern_width - 1 - x;
    const below = pattern_height - 1 - y;
    return switch (orientation) {
        .up => .{ x, y },
        .up_mirrored => .{ right, y },
        .down => .{ right, below },
        .down_mirrored => .{ x, below },
        .left_mirrored => .{ y, x },
        .right => .{ below, x },
        .right_mirrored => .{ below, right },
        .left => .{ y, right },
    };
}

test "turning moves every pixel and changes none, nor the alpha, depth or colour space" {
    for (formats) |format| {
        const pattern = try createPattern(format);
        defer pattern.deinit();
        for (cases) |case| {
            const options: imageio.EncodeOptions = .{ .orientation = case.orientation };
            const encoded = try imageio.encodeImage(pattern, .tiff, options);
            defer encoded.deinit();
            const stored = try imageio.decodeImage(encoded);
            defer stored.deinit();
            const upright = try imageio.decodeUprightImage(encoded);
            defer upright.deinit();
            try std.testing.expectEqual(format.bits_per_component, upright.bitsPerComponent());
            try std.testing.expectEqual(format.bitmap_info.alpha, upright.alphaInfo());
            // Both were made with a colour space.
            const expected_space = pattern.space().?.toRaw();
            const actual_space = upright.space().?.toRaw();
            try std.testing.expect(raw.CFEqual(expected_space, actual_space) != 0);
            try expectTurned(case.orientation, stored, upright, format.bytes_per_pixel);
        }
    }
}

fn expectTurned(orientation: Orientation, stored: Image, upright: Image, pixel_size: u32) !void {
    const stored_data = try stored.copyData();
    defer stored_data.deinit();
    const upright_data = try upright.copyData();
    defer upright_data.deinit();
    for (0..pattern_height) |y| {
        for (0..pattern_width) |x| {
            const to_x, const to_y = uprightPlace(orientation, x, y);
            const from = y * stored.bytesPerRow() + x * pixel_size;
            const to = to_y * upright.bytesPerRow() + to_x * pixel_size;
            try std.testing.expectEqualSlices(
                u8,
                stored_data.bytes()[from..][0..pixel_size],
                upright_data.bytes()[to..][0..pixel_size],
            );
        }
    }
}

test "a picture with a palette, which no context can hold, is turned as well" {
    const base: color.ColorSpace = try .named(.srgb);
    defer base.deinit();
    const palette = [_]u8{ 255, 0, 0, 0, 255, 0, 0, 0, 255, 255, 255, 255 };
    const space = color.ColorSpace.fromRaw(
        raw.CGColorSpaceCreateIndexed(base.toRaw(), palette.len / 3 - 1, &palette),
    ).?; // Four colours are as many as the last index says.
    defer space.deinit();

    // Four quarters again, so that the corners can be checked.
    var indices: [40 * 20]u8 = undefined;
    for (&indices, 0..) |*index, position| {
        const is_right = position % 40 >= 20;
        const is_bottom = position >= 40 * 10;
        index.* = @as(u8, @intFromBool(is_right)) + @as(u8, @intFromBool(is_bottom)) * 2;
    }
    const provider: image_mod.DataProvider = try .initCopy(&indices);
    defer provider.deinit();
    const picture: Image = try .init(.{
        .width = 40,
        .height = 20,
        .bits_per_pixel = 8,
        .bytes_per_row = 40,
        .space = space,
        .bitmap_info = .{ .alpha = .none },
        .provider = provider,
    });
    defer picture.deinit();

    for (cases) |case| {
        const options: imageio.EncodeOptions = .{ .orientation = case.orientation };
        const encoded = try imageio.encodeImage(picture, .png, options);
        defer encoded.deinit();
        const stored = try imageio.decodeImage(encoded);
        defer stored.deinit();
        try std.testing.expectEqual(.indexed, stored.space().?.model());
        const upright = try imageio.decodeUprightImage(encoded);
        defer upright.deinit();
        const swaps = case.orientation.swapsWidthAndHeight();
        try std.testing.expectEqual(@as(usize, if (swaps) 20 else 40), upright.width());
        try expectCorners(case.corners, upright, 0);
    }
}
