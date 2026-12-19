//! Screen capture from Zig: list what there is to capture, stream the
//! main display for a moment, and hand each frame to the GPU without a
//! copy.
//!
//!     zig build run-capture
//!     zig build run-capture -- --seconds 5
//!     zig build run-capture -- --screenshot screen.png   # one still, to a PNG
//!
//! Needs Screen Recording permission for the terminal it runs in (System
//! Settings > Privacy & Security > Screen & System Audio Recording). The
//! first run asks.
//!
//! R3 exception: this example MAY allocate as it runs, because it captures for a moment and
//! exits. Its waits finish on ScreenCaptureKit's threads, so `gpa` MUST be safe to free from any
//! thread.
//!
//! R5 exception: an example MAY have no assertion, because it only shows the calls, and what
//! they return is outside data. It MUST stop with an error when one fails.

const std = @import("std");
const mac = @import("mac");
const objc = mac.objc;
const sck = mac.screencapturekit;
const corevideo = mac.corevideo;
const metal = mac.metal;
const cg = mac.cg;

const print = std.debug.print;

/// The waits here finish on ScreenCaptureKit's threads, so their memory
/// comes from an allocator that is safe to free from any thread.
const gpa = std.heap.smp_allocator;

/// What to do, from the command line.
const Options = struct {
    seconds: f64 = 2,
    screenshot_path: ?[]const u8 = null,

    const seconds_max = 3600;

    fn parse(args: []const [:0]const u8) !Options {
        var options: Options = .{};
        var i: usize = 1;
        while (i + 1 < args.len) : (i += 1) {
            if (std.mem.eql(u8, args[i], "--seconds")) {
                i += 1;
                options.seconds = try std.fmt.parseFloat(f64, args[i]);
                // Written so that NaN is refused as well.
                if (!(options.seconds > 0 and options.seconds <= seconds_max))
                    return error.SecondsOutOfRange;
            } else if (std.mem.eql(u8, args[i], "--screenshot")) {
                i += 1;
                options.screenshot_path = args[i];
            }
        }
        return options;
    }
};

/// The GPU that frames are handed to, if there is one.
const Gpu = struct {
    device: if (mac.features.metal) ?metal.Device else void,
    cache: ?Recorder.Cache,

    fn init() !Gpu {
        if (comptime !mac.features.metal) return .{ .device = {}, .cache = null };
        const device = metal.createSystemDefaultDevice() orelse return .{
            .device = null,
            .cache = null,
        };
        errdefer device.release();
        return .{ .device = device, .cache = try corevideo.MetalTextureCache.init(device) };
    }

    fn deinit(self: Gpu) void {
        if (comptime !mac.features.metal) return;
        if (self.cache) |cache| cache.deinit();
        if (self.device) |device| device.release();
    }
};

/// What the stream's handler sees. It runs on the stream's own queue, so
/// the counters are atomic.
const Recorder = struct {
    frames: std.atomic.Value(u32) = .init(0),
    textures: std.atomic.Value(u32) = .init(0),
    width: std.atomic.Value(usize) = .init(0),
    height: std.atomic.Value(usize) = .init(0),
    cache: ?Cache,

    const Cache = if (mac.features.metal) corevideo.MetalTextureCache else void;

    pub fn frame(self: *Recorder, f: sck.Frame) void {
        const pixels = f.pixelBuffer();
        self.width.store(pixels.width(), .monotonic);
        self.height.store(pixels.height(), .monotonic);
        // The counts are read once, at the end; what they were is no use here.
        _ = self.frames.fetchAdd(1, .monotonic);

        // The capture as a Metal texture: the same IOSurface, no upload.
        // A renderer would encode a pass sampling `texture.texture()` here.
        if (comptime mac.features.metal) if (self.cache) |cache| {
            // A frame with no texture is left out of `textures`, which is printed.
            const texture = cache.texture(pixels, .{}) catch return;
            defer texture.deinit();
            _ = self.textures.fetchAdd(1, .monotonic);
            cache.flush();
        };
    }

    pub fn stopped(_: *Recorder, failure: mac.foundation.ErrorObject) void {
        print("stream stopped: {f}\n", .{failure});
    }
};

pub fn main(init: std.process.Init) !void {
    if (!mac.features.screencapturekit) {
        print("built without -Dscreencapturekit\n", .{});
        return;
    }
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    const io = init.io;
    const options = try Options.parse(try init.minimal.args.toSlice(init.arena.allocator()));

    if (!sck.hasPermission()) {
        print(
            \\No Screen Recording permission. Grant it to this terminal in System Settings >
            \\Privacy & Security > Screen & System Audio Recording, then run this again.
            \\
        , .{});
        // The answer comes too late for this run.
        _ = sck.requestPermission();
        return;
    }

    var details: mac.foundation.ErrorObject = undefined;
    const content = sck.shareableContent(gpa, io, .{}, &details) catch |err| {
        if (err == error.Failed) {
            defer details.deinit();
            print("could not list shareable content: {f}\n", .{details});
            return;
        }
        return err;
    };
    defer content.release();

    const displays = content.displays();
    print("{d} display(s), {d} window(s) on screen, {d} app(s)\n", .{
        displays.count(), content.windows().count(), content.applications().count(),
    });
    const display = displays.first() orelse return;
    print(
        "capturing display {d}: {d}x{d} points\n",
        .{ display.displayID(), display.width(), display.height() },
    );

    const filter = sck.ContentFilter.alloc().initWithDisplayExcludingWindows(display, .init(&.{}));
    defer filter.release();
    const config = sck.StreamConfiguration.new();
    defer config.release();
    // Pixels rather than points: twice as many on a Retina display.
    const scale: usize = @intFromFloat(@max(1, filter.pointPixelScale()));
    config.setWidth(@as(usize, @intCast(display.width())) * scale);
    config.setHeight(@as(usize, @intCast(display.height())) * scale);
    config.setPixelFormat(@backingInt(corevideo.PixelFormat.bgra));
    config.setShowsCursor(true);

    if (options.screenshot_path) |path| return saveScreenshot(io, filter, config, path);
    return stream(io, filter, config, options.seconds);
}

fn saveScreenshot(
    io: std.Io,
    filter: sck.ContentFilter,
    config: sck.StreamConfiguration,
    path: []const u8,
) !void {
    var details: mac.foundation.ErrorObject = undefined;
    const image = sck.screenshot(gpa, io, filter, config, &details) catch |err| {
        if (err == error.Failed) {
            defer details.deinit();
            print("screenshot failed: {f}\n", .{details});
            return;
        }
        return err;
    };
    defer image.deinit();
    if (!mac.features.imageio) {
        return std.debug.print("built without -Dimageio: not writing {s}\n", .{path});
    }
    try cg.imageio.writeImage(image, path, .png, .{});
    print("wrote {s}: {d}x{d}\n", .{ path, image.width(), image.height() });
}

fn stream(
    io: std.Io,
    filter: sck.ContentFilter,
    config: sck.StreamConfiguration,
    seconds: f64,
) !void {
    const gpu = try Gpu.init();
    defer gpu.deinit();

    var details: mac.foundation.ErrorObject = undefined;
    var recorder: Recorder = .{ .cache = gpu.cache };
    const capture = sck.Stream.init(filter, config, &recorder, Recorder, &details) catch |err| {
        if (err == error.Failed) {
            defer details.deinit();
            print("could not make the stream: {f}\n", .{details});
            return;
        }
        return err;
    };
    defer capture.deinit();

    const started = std.Io.Clock.awake.now(io);
    try capture.start(gpa, io, null);
    try io.sleep(.fromNanoseconds(@intFromFloat(seconds * std.time.ns_per_s)), .awake);
    try capture.stop(gpa, io, null);
    const elapsed = @as(
        f64,
        @floatFromInt(started.durationTo(std.Io.Clock.awake.now(io)).nanoseconds),
    ) / std.time.ns_per_s;

    const frames = recorder.frames.load(.monotonic);
    print("{d} frames of {d}x{d} in {d:.2}s: {d:.1} fps, {d} as Metal textures\n", .{
        frames,
        recorder.width.load(.monotonic),
        recorder.height.load(.monotonic),
        elapsed,
        @as(f64, @floatFromInt(frames)) / elapsed,
        recorder.textures.load(.monotonic),
    });
    print("(ScreenCaptureKit sends a frame only when something on screen changes.)\n", .{});
}
