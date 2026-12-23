//! Reading and writing image files, under `-Dimageio` (on by default).
//!
//! CoreGraphics draws; it does not encode. It can decode PNG and JPEG --
//! `Image.initPng` and `Image.initJpeg` -- but it cannot write either, so
//! getting a drawing out of a bitmap context and into a file goes through
//! ImageIO, a separate framework that ships with the same systems.
//!
//! ```zig
//! const ctx = try cg.Context.initBitmap(.{ .width = 400, .height = 300 });
//! defer ctx.deinit();
//! // ... draw ...
//! try cg.imageio.writeContext(ctx, "out.png", .png, .{});
//! ```
//!
//! The formats are named rather than spelled as the uniform type
//! identifier strings ImageIO actually takes, so a typo is a compile error
//! instead of a null destination.
//!
//! A camera often stores a picture on its side, with an `Orientation` that
//! says how to turn it. `readImage`, `decodeImage` and `Source.imageAt` give
//! the pixels as they are stored; `decodeUprightImage` and
//! `Source.uprightImageAt` give the picture as it is meant to be seen.
//!
//! R5 exception: a function MAY have no assertion, because most of them only convert their
//! arguments and call Apple's API. What comes back is outside data, so it MUST be handled as
//! an error or a null, not asserted. A function with a contract of its own MUST assert it.

const std = @import("std");
const raw = @import("mac_raw");
const errors = @import("../errors.zig");
const cf = @import("../cf.zig");
const geometry = @import("geometry.zig");
const image_mod = @import("image.zig");
const context_mod = @import("context.zig");

const Error = errors.Error;
const Image = image_mod.Image;
const BitmapInfo = image_mod.BitmapInfo;
const AffineTransform = geometry.AffineTransform;
const Context = context_mod.Context;

/// True when the package was built with `-Dimageio` (the default). The
/// namespace still exists when it was not, with this set to false and
/// nothing else in it.
pub const enabled = true;

/// The formats this module names. ImageIO knows more -- the full list is
/// `CGImageDestinationCopyTypeIdentifiers` -- and `Format.other` passes a
/// uniform type identifier through for those.
pub const Format = union(enum) {
    png,
    jpeg,
    tiff,
    gif,
    bmp,
    /// HEIF with HEVC, the format an iPhone camera writes.
    heic,
    /// Any other uniform type identifier, such as `"public.jpeg-2000"`.
    other: [:0]const u8,

    fn identifier(self: Format) [:0]const u8 {
        return switch (self) {
            .png => "public.png",
            .jpeg => "public.jpeg",
            .tiff => "public.tiff",
            .gif => "com.compuserve.gif",
            .bmp => "com.microsoft.bmp",
            .heic => "public.heic",
            .other => |uti| uti,
        };
    }
};

/// `CGImagePropertyOrientation`: how a stored picture has to be turned to be
/// upright. The names are Apple's, and the numbers the ones of EXIF and TIFF.
pub const Orientation = enum(u32) {
    /// Stored as it is seen.
    up = 1,
    /// To be flipped left to right.
    up_mirrored = 2,
    /// Upside down.
    down = 3,
    /// To be flipped top to bottom.
    down_mirrored = 4,
    /// To be turned a quarter clockwise, and then flipped left to right.
    left_mirrored = 5,
    /// To be turned a quarter clockwise: an iPhone held upright.
    right = 6,
    /// To be turned a quarter anticlockwise, and then flipped left to right.
    right_mirrored = 7,
    /// To be turned a quarter anticlockwise.
    left = 8,

    /// Whether the upright picture is as wide as the stored one is high, and
    /// as high as it is wide.
    pub fn swapsWidthAndHeight(self: Orientation) bool {
        return switch (self) {
            .up, .up_mirrored, .down, .down_mirrored => false,
            .left_mirrored, .right, .right_mirrored, .left => true,
        };
    }

    /// The orientation a file gives. It comes from outside, so anything that
    /// is not one of the eight is `.up`.
    fn fromProperty(value: ?i64) Orientation {
        return switch (value orelse return .up) {
            2 => .up_mirrored,
            3 => .down,
            4 => .down_mirrored,
            5 => .left_mirrored,
            6 => .right,
            7 => .right_mirrored,
            8 => .left,
            else => .up,
        };
    }

    /// Moves the stored picture, drawn at the origin at `stored` size, to
    /// where it is upright, with its bottom left at the origin again.
    fn transform(self: Orientation, stored: geometry.Size) AffineTransform {
        std.debug.assert(stored.width > 0);
        std.debug.assert(stored.height > 0);
        const w = stored.width;
        const h = stored.height;
        return switch (self) {
            .up => .identity,
            .up_mirrored => .init(-1, 0, 0, 1, w, 0),
            .down => .init(-1, 0, 0, -1, w, h),
            .down_mirrored => .init(1, 0, 0, -1, 0, h),
            .left_mirrored => .init(0, -1, -1, 0, h, w),
            .right => .init(0, -1, 1, 0, 0, w),
            .right_mirrored => .init(0, 1, 1, 0, 0, 0),
            .left => .init(0, 1, -1, 0, h, 0),
        };
    }
};

pub const EncodeOptions = struct {
    /// 0 to 1, for the formats that lose detail -- JPEG and HEIC. Ignored
    /// by PNG and the other lossless formats.
    ///
    /// null takes ImageIO's own default, which is **not** maximum quality:
    /// on a 6016x3384 screenshot it produced a 2.0 MB JPEG where
    /// `.quality = 1.0` produced 5.3 MB. Say what you want rather than
    /// inheriting that.
    ///
    /// PNG is lossless whatever this says, so a capture written with
    /// `.png` keeps every pixel exactly.
    quality: ?f64 = null,

    /// How the picture has to be turned to be upright, written beside it. The
    /// pixels are stored as they are. null writes none, which means `.up`.
    orientation: ?Orientation = null,
};

/// Encodes `img` and writes it to `path`, replacing whatever was there.
pub fn writeImage(img: Image, path: []const u8, format: Format, options: EncodeOptions) Error!void {
    const url = try cf.Url.initFilePath(path);
    defer url.deinit();

    const type_name = try cf.String.init(format.identifier());
    defer type_name.deinit();

    const destination = raw.CGImageDestinationCreateWithURL(
        url.toRaw(),
        type_name.toRaw(),
        1,
        null,
    );
    const checked = try errors.checkPtr(destination);
    defer raw.CFRelease(checked);

    try addAndFinalize(checked, img, options);
}

/// Encodes `img` into memory. The caller owns the returned `cf.Data`.
pub fn encodeImage(img: Image, format: Format, options: EncodeOptions) Error!cf.Data {
    const buffer = try cf.MutableData.init(0);
    errdefer buffer.deinit();

    const type_name = try cf.String.init(format.identifier());
    defer type_name.deinit();

    const destination = raw.CGImageDestinationCreateWithData(
        buffer.toRaw(),
        type_name.toRaw(),
        1,
        null,
    );
    const checked = try errors.checkPtr(destination);
    defer raw.CFRelease(checked);

    try addAndFinalize(checked, img, options);

    // The mutable buffer and the immutable view are the same object, so
    // this hands ownership over rather than copying.
    return .{ .handle = buffer.handle };
}

/// Snapshots a bitmap context and writes it out, which is the two calls
/// this is nearly always a pair of.
pub fn writeContext(
    ctx: Context,
    path: []const u8,
    format: Format,
    options: EncodeOptions,
) Error!void {
    const snapshot = try ctx.createImage();
    defer snapshot.deinit();
    try writeImage(snapshot, path, format, options);
}

fn addAndFinalize(
    destination: *raw.struct_CGImageDestination,
    img: Image,
    options: EncodeOptions,
) Error!void {
    const properties = try createProperties(options);
    defer if (properties) |created| created.deinit();
    raw.CGImageDestinationAddImage(
        destination,
        img.toRaw(),
        if (properties) |created| created.toRaw() else null,
    );

    // Nothing is written until this, and it is the only call that reports
    // whether the encode worked.
    try errors.check(raw.CGImageDestinationFinalize(destination));
}

/// The options as ImageIO takes them, or null when none is set. Yours.
fn createProperties(options: EncodeOptions) Error!?cf.Dictionary {
    if (options.quality == null and options.orientation == null) return null;
    const created = try errors.checkPtr(raw.CFDictionaryCreateMutable(
        null,
        0,
        &raw.kCFTypeDictionaryKeyCallBacks,
        &raw.kCFTypeDictionaryValueCallBacks,
    ));
    errdefer raw.CFRelease(created);

    if (options.quality) |quality| {
        const boxed = try cf.Number.initFloat(quality);
        defer boxed.deinit(); // The dictionary keeps it.
        const key = raw.kCGImageDestinationLossyCompressionQuality;
        raw.CFDictionarySetValue(created, key, boxed.toRaw());
    }
    if (options.orientation) |orientation| {
        const boxed = try cf.Number.initInt(@backingInt(orientation));
        defer boxed.deinit();
        raw.CFDictionarySetValue(created, raw.kCGImagePropertyOrientation, boxed.toRaw());
    }
    const properties: cf.Dictionary = .{ .handle = created };
    std.debug.assert(properties.count() > 0);
    return properties;
}

/// Decodes the first image of a file, whatever format it is in. Its
/// orientation is ignored: `Source.uprightImageAt` applies it.
pub fn readImage(path: []const u8) Error!Image {
    const source = try Source.initFile(path);
    defer source.deinit();
    return source.imageAt(0);
}

/// Decodes the first image of an encoded buffer. Its orientation is ignored:
/// `decodeUprightImage` applies it.
pub fn decodeImage(data: cf.Data) Error!Image {
    const source = try Source.initData(data);
    defer source.deinit();
    return source.imageAt(0);
}

/// Decodes the first image of an encoded buffer, turned as its orientation
/// says. The caller owns the result. See `Source.uprightImageAt`.
pub fn decodeUprightImage(data: cf.Data) Error!Image {
    const source = try Source.initData(data);
    defer source.deinit();
    return source.uprightImageAt(0);
}

/// A decoder. Worth using directly for a file that holds more than one
/// image -- an animated GIF, a multi-page TIFF, an icon set -- or to read
/// the dimensions without decoding the pixels.
pub const Source = struct {
    handle: *raw.struct_CGImageSource,

    pub fn initFile(path: []const u8) Error!Source {
        const url = try cf.Url.initFilePath(path);
        defer url.deinit();

        const created = raw.CGImageSourceCreateWithURL(url.toRaw(), null);
        return .{ .handle = try errors.checkPtr(created) };
    }

    pub fn initData(data: cf.Data) Error!Source {
        const created = raw.CGImageSourceCreateWithData(data.toRaw(), null);
        return .{ .handle = try errors.checkPtr(created) };
    }

    pub fn deinit(self: Source) void {
        raw.CFRelease(self.handle);
    }

    pub inline fn toRaw(self: Source) raw.CGImageSourceRef {
        return self.handle;
    }

    /// How many images the file holds. Indices below are 0-based, unlike
    /// PDF page numbers.
    pub fn count(self: Source) usize {
        return raw.CGImageSourceGetCount(self.handle);
    }

    /// The uniform type identifier of the format that was recognised,
    /// borrowed -- `"public.png"` and so on.
    pub fn format(self: Source) ?cf.String {
        return cf.String.fromRaw(raw.CGImageSourceGetType(self.handle));
    }

    /// Decodes image `index`. The caller owns the result. The pixels are as
    /// they are stored, and the orientation is ignored: `uprightImageAt`
    /// applies it.
    pub fn imageAt(self: Source, index: usize) Error!Image {
        if (index >= self.count()) return Error.RangeCheck;
        const created = raw.CGImageSourceCreateImageAtIndex(self.handle, index, null);
        return .{ .handle = try errors.checkPtr(created) };
    }

    /// How image `index` has to be turned to be upright, read without
    /// decoding the image. `.up` when the file does not say, or says
    /// something that is not an orientation.
    pub fn orientationAt(self: Source, index: usize) Error!Orientation {
        const properties = try self.propertiesAt(index);
        defer properties.deinit();
        return .fromProperty(properties.getInt(raw.kCGImagePropertyOrientation));
    }

    /// Decodes image `index` at its full size, turned as its orientation says.
    /// The caller owns the result.
    ///
    /// When that is `.up`, this is what `imageAt` gives. Otherwise it is a
    /// copy with the same colour space and depth, whose alpha, if it has any,
    /// is premultiplied. The few images that no bitmap context can hold, such
    /// as one with a palette, become what ImageIO makes of them, which is RGB.
    pub fn uprightImageAt(self: Source, index: usize) Error!Image {
        const orientation = try self.orientationAt(index);
        const stored = try self.imageAt(index);
        if (orientation == .up) return stored;
        defer stored.deinit();

        const swaps = orientation.swapsWidthAndHeight();
        const width = if (swaps) stored.height() else stored.width();
        const height = if (swaps) stored.width() else stored.height();
        const upright = if (turnedLayout(stored)) |layout|
            try drawTurned(stored, orientation, layout)
        else
            try self.turnedThumbnailAt(index, @max(width, height));
        errdefer upright.deinit();
        // ImageIO chose the size of a thumbnail, so this is not only an assertion.
        if (upright.width() != width) return Error.Failed;
        if (upright.height() != height) return Error.Failed;
        return upright;
    }

    /// Image `index` as ImageIO turns it, not scaled when `side_max` is its
    /// longer side. It can come in another colour space or depth.
    fn turnedThumbnailAt(self: Source, index: usize, side_max: usize) Error!Image {
        std.debug.assert(index < self.count());
        std.debug.assert(side_max > 0);
        const side = try cf.Number.initInt(@intCast(side_max));
        defer side.deinit();
        const yes = cf.Boolean.of(true).asType();
        // The keys are constants of ImageIO's, which are never null.
        const options = try cf.Dictionary.initFixed(.{
            .{
                .key = cf.Type.fromRaw(raw.kCGImageSourceCreateThumbnailFromImageAlways).?,
                .value = yes,
            },
            .{
                .key = cf.Type.fromRaw(raw.kCGImageSourceCreateThumbnailWithTransform).?,
                .value = yes,
            },
            .{
                .key = cf.Type.fromRaw(raw.kCGImageSourceThumbnailMaxPixelSize).?,
                .value = side.asType(),
            },
        });
        defer options.deinit();
        const created = raw.CGImageSourceCreateThumbnailAtIndex(
            self.handle,
            index,
            options.toRaw(),
        );
        return .{ .handle = try errors.checkPtr(created) };
    }

    /// The metadata for image `index`, as a dictionary the caller owns.
    /// `size` reads the two entries that are almost always what is wanted.
    pub fn propertiesAt(self: Source, index: usize) Error!cf.Dictionary {
        if (index >= self.count()) return Error.RangeCheck;
        const copied = raw.CGImageSourceCopyPropertiesAtIndex(self.handle, index, null);
        return .{ .handle = try errors.checkPtr(copied) };
    }

    /// The pixel dimensions of image `index`, read from the header without
    /// decoding the image. They are as stored, and the orientation is ignored:
    /// `Orientation.swapsWidthAndHeight` says whether the upright image has
    /// them the other way round.
    pub fn sizeAt(self: Source, index: usize) Error!struct { width: usize, height: usize } {
        const properties = try self.propertiesAt(index);
        defer properties.deinit();

        const w = properties.getInt(raw.kCGImagePropertyPixelWidth) orelse return Error.Failed;
        const h = properties.getInt(raw.kCGImagePropertyPixelHeight) orelse return Error.Failed;
        // From the file, so anything might be in them.
        return .{
            .width = std.math.cast(usize, w) orelse return Error.Failed,
            .height = std.math.cast(usize, h) orelse return Error.Failed,
        };
    }
};

/// How a bitmap context can hold `img` with nothing lost, or null when none can.
fn turnedLayout(img: Image) ?BitmapInfo {
    const space = img.space() orelse return null; // A mask has none.
    if (!raw.CGColorSpaceSupportsOutput(space.toRaw())) return null;
    const opaque_image = switch (img.alphaInfo()) {
        .none, .none_skip_last, .none_skip_first => true,
        .premultiplied_last, .premultiplied_first, .last, .first => false,
        .alpha_only, _ => return null,
    };
    const component = img.bitmapInfo().component;
    const byte_order: image_mod.ByteOrder = switch (img.bitsPerComponent()) {
        8 => .default,
        16 => .little_16,
        32 => if (component == .float) .little_32 else return null,
        else => return null,
    };
    const alpha: image_mod.AlphaInfo = switch (space.model()) {
        .monochrome => if (opaque_image) .none else .premultiplied_last,
        .rgb => if (opaque_image) .none_skip_last else .premultiplied_last,
        .cmyk => if (opaque_image) .none else return null,
        else => return null,
    };
    return .{ .alpha = alpha, .component = component, .byte_order = byte_order };
}

/// `stored` turned by `orientation`. Each pixel lands on exactly one other, so
/// none is blended with its neighbours. The caller owns the result.
///
/// CoreGraphics gets the end of the last row wrong when it turns grey, CMYK or
/// floating-point pixels: it repeats an earlier one. So what it turns has a row
/// to spare below the picture, which lands outside the result.
fn drawTurned(stored: Image, orientation: Orientation, layout: BitmapInfo) Error!Image {
    std.debug.assert(orientation != .up);
    const spare_row_count = 1;
    const padded_context = try Context.initBitmap(.{
        .width = stored.width(),
        .height = stored.height() + spare_row_count,
        .space = stored.space(),
        .bits_per_component = stored.bitsPerComponent(),
        .bitmap_info = layout,
    });
    defer padded_context.deinit();
    padded_context.setInterpolationQuality(.none);
    padded_context.setBlendMode(.copy);
    padded_context.drawImage(stored.bounds().offset(0, spare_row_count), stored);
    const padded = try padded_context.createImage();
    defer padded.deinit();

    const swaps = orientation.swapsWidthAndHeight();
    const context = try Context.initBitmap(.{
        .width = if (swaps) stored.height() else stored.width(),
        .height = if (swaps) stored.width() else stored.height(),
        .space = stored.space(),
        .bits_per_component = stored.bitsPerComponent(),
        .bitmap_info = layout,
    });
    defer context.deinit();
    context.setInterpolationQuality(.none);
    context.setBlendMode(.copy);
    context.concat(orientation.transform(stored.size()));
    context.drawImage(padded.bounds().offset(0, -spare_row_count), padded);
    return context.createImage();
}

test {
    _ = @import("imageio_tests.zig");
}

test "a drawing survives a round trip through PNG" {
    const ctx = try Context.initBitmap(.{ .width = 8, .height = 8 });
    defer ctx.deinit();

    ctx.setFillColor(.rgb(1, 0, 0));
    ctx.fillRect(ctx.bitmapBounds());

    const snapshot = try ctx.createImage();
    defer snapshot.deinit();

    const encoded = try encodeImage(snapshot, .png, .{});
    defer encoded.deinit();

    // A PNG starts with a fixed eight-byte signature.
    try std.testing.expectEqualSlices(
        u8,
        &.{ 0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A },
        encoded.bytes()[0..8],
    );

    const decoded = try decodeImage(encoded);
    defer decoded.deinit();
    try std.testing.expectEqual(@as(usize, 8), decoded.width());
    try std.testing.expectEqual(@as(usize, 8), decoded.height());
}

test "a source reads dimensions without decoding" {
    const ctx = try Context.initBitmap(.{ .width = 12, .height = 5 });
    defer ctx.deinit();
    ctx.setFillColor(.rgb(0, 0, 1));
    ctx.fillRect(ctx.bitmapBounds());

    const snapshot = try ctx.createImage();
    defer snapshot.deinit();

    const encoded = try encodeImage(snapshot, .png, .{});
    defer encoded.deinit();

    const source = try Source.initData(encoded);
    defer source.deinit();

    try std.testing.expectEqual(@as(usize, 1), source.count());
    const dimensions = try source.sizeAt(0);
    try std.testing.expectEqual(@as(usize, 12), dimensions.width);
    try std.testing.expectEqual(@as(usize, 5), dimensions.height);

    const identifier = try source.format().?.toOwnedSlice(std.testing.allocator);
    defer std.testing.allocator.free(identifier);
    try std.testing.expectEqualStrings("public.png", identifier);

    try std.testing.expectError(Error.RangeCheck, source.imageAt(1));
}

test "quality is honoured by the formats that lose detail" {
    const ctx = try Context.initBitmap(.{ .width = 64, .height = 64 });
    defer ctx.deinit();

    // Something with enough detail that quality actually changes the size.
    var i: usize = 0;
    while (i < 64) : (i += 2) {
        const f: f64 = @floatFromInt(i);
        ctx.setFillColor(.rgb(f / 64, 1 - f / 64, 0.5));
        ctx.fillRect(.init(f, 0, 2, 64));
    }

    const snapshot = try ctx.createImage();
    defer snapshot.deinit();

    const low = try encodeImage(snapshot, .jpeg, .{ .quality = 0.1 });
    defer low.deinit();
    const high = try encodeImage(snapshot, .jpeg, .{ .quality = 1.0 });
    defer high.deinit();

    try std.testing.expect(low.bytes().len < high.bytes().len);
}

test "writing to a file produces one that reads back" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    // `tmpDir` puts its directory at a known place relative to the cwd,
    // and CoreFoundation resolves a relative path against the cwd too.
    const file_path = try std.fmt.allocPrint(
        std.testing.allocator,
        ".zig-cache/tmp/{s}/out.png",
        .{tmp.sub_path},
    );
    defer std.testing.allocator.free(file_path);

    const ctx = try Context.initBitmap(.{ .width = 6, .height = 3 });
    defer ctx.deinit();
    ctx.setFillColor(.rgb(0, 1, 0));
    ctx.fillRect(ctx.bitmapBounds());

    try writeContext(ctx, file_path, .png, .{});

    const loaded = try readImage(file_path);
    defer loaded.deinit();
    try std.testing.expectEqual(@as(usize, 6), loaded.width());
    try std.testing.expectEqual(@as(usize, 3), loaded.height());
}
