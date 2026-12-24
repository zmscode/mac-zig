//! A view that shows Metal: backed by a `CAMetalLayer`, redrawn once per
//! display refresh, with the drawing done by Zig.
//!
//! ```zig
//! const Renderer = struct {
//!     pub fn draw(self: *Renderer, frame: appkit.MetalView.Frame) void {
//!         const commands = frame.queue.commandBuffer().?;
//!         const encoder = commands.renderCommandEncoderWithDescriptor(
//!             frame.renderPass(metal.clearColor(0.1, 0.1, 0.12, 1)),
//!         ).?;
//!         // ... draw ...
//!         encoder.endEncoding();
//!         frame.present(commands);
//!     }
//!
//!     pub fn resized(self: *Renderer, pixels: cg.Size) void { ... }   // optional
//!     pub fn wantsFrame(self: *Renderer) bool { ... }                 // optional
//! };
//!
//! var renderer: Renderer = .{};
//! const view = try appkit.MetalView.init(.{ .frame = rect }, &renderer, Renderer);
//! defer view.deinit();
//! window.setContentView(view.asView());
//! ```
//!
//! ## The loop
//!
//! Drawing is driven by a display link -- a callback timed to the screen
//! the view is on, at its refresh rate, ProMotion included -- which starts
//! when the view goes into a window and stops when it leaves one. Before
//! macOS 14, which has no display link for a view, CoreVideo's display
//! link stands in (under `-Dcorevideo`; a 60 Hz timer without it), its
//! ticks forwarded to the main thread. `Options.timing` picks one
//! explicitly. Drawing always runs on the main thread, and each frame has
//! its own autorelease pool.
//!
//! A frame is skipped while the window is hidden, minimised or covered, and
//! when no drawable is free -- which is how a frame that runs long shows up.
//!
//! `wantsFrame` is asked before each frame, and no drawable is taken when it
//! says no. `setPaused` stops the asking too, for a view with nothing to draw
//! until something happens. Both are called on the main thread.

const std = @import("std");
const cast = @import("../cast.zig");
const objc = @import("../objc/objc.zig");
const foundation = @import("../foundation/foundation.zig");
const cg = @import("../cg/cg.zig");
const metal = @import("../metal/metal.zig");
const errors = @import("../errors.zig");
const generated = @import("generated.zig");
const dispatch = @import("../dispatch/dispatch.zig");
// R8 exception: the feature flags MAY choose what is compiled, because a dependent links only
// the frameworks it asks for. Each flag MUST also be listed in README's "Build options".
const has_corevideo = @import("mac_build_options").corevideo;
const corevideo = if (has_corevideo) @import("../corevideo/corevideo.zig") else struct {};

const Error = errors.Error;

pub const MetalView = struct {
    instance: Instance,

    pub const Options = struct {
        /// Where the view starts, in its superview's points.
        frame: cg.Rect,
        /// The GPU to draw with; null picks the system default.
        device: ?metal.Device = null,
        /// The drawable's pixel format. `bgra8_unorm` is what the display
        /// takes natively; `bgra8_unorm_srgb` for gamma-correct blending.
        pixel_format: metal.PixelFormat = .bgra8_unorm,
        /// Leave false unless the drawable's texture must be sampled or
        /// read back; true lets Metal keep it in a faster, write-only form.
        readable: bool = false,
        /// What times the frames.
        timing: Timing = .automatic,
    };

    pub const Timing = enum {
        /// The view's own display link on macOS 14 and later; before that,
        /// `core_video` if the package has it, else `timer`.
        automatic,
        /// `CVDisplayLink`, on CoreVideo's thread, forwarded to the main
        /// thread -- a tick that arrives while the last is still waiting
        /// there is dropped. Needs `-Dcorevideo`; falls back to `timer`.
        core_video,
        /// A 60 Hz `NSTimer`, whatever the display's rate.
        timer,
    };

    /// One frame's worth of what `draw` needs.
    pub const Frame = struct {
        drawable: metal.MetalDrawable,
        /// The drawable's texture: what to render into.
        texture: metal.Texture,
        device: metal.Device,
        queue: metal.CommandQueue,
        /// In pixels -- points times the display's scale.
        size: cg.Size,
        /// Seconds since the view started drawing. A pause counts.
        time: f64,
        /// Seconds since the previous frame. 0 for the first, and for the
        /// first after a pause, so that nothing that moves jumps.
        delta: f64,
        /// How many frames came before this one.
        index: u64,

        /// A render pass into this frame's texture, cleared to `clear`
        /// first. Autoreleased.
        pub fn renderPass(self: Frame, clear: metal.ClearColor) metal.RenderPassDescriptor {
            std.debug.assert(self.size.width >= 1);
            std.debug.assert(self.size.height >= 1);
            const pass = metal.RenderPassDescriptor.renderPassDescriptor();
            const color = pass.colorAttachments().objectAtIndexedSubscript(0);
            color.setTexture(self.texture);
            color.setLoadAction(.clear);
            color.setClearColor(clear);
            color.setStoreAction(.store);
            return pass;
        }

        /// Schedules this frame's drawable to be shown when `commands`
        /// finishes, and commits them.
        pub fn present(self: Frame, commands: metal.CommandBuffer) void {
            // A buffer is committed once.
            std.debug.assert(commands.status() == .not_enqueued or commands.status() == .enqueued);
            commands.presentDrawable(self.drawable.into(metal.Drawable));
            commands.commit();
        }
    };

    /// A view that calls `Handlers.draw(context, frame)` each frame, and
    /// `Handlers.resized(context, pixels)` -- if there is one -- when its
    /// drawable changes size. `Handlers.wantsFrame(context) bool`, if there
    /// is one, is asked before each frame whether to draw it. `context` is a
    /// pointer that must outlive the view. Yours to `deinit`.
    // R8 exception: `context` MAY be `anytype`, because the caller's state can be any type.
    // It MUST be a pointer to one item, which `cast.checkPointer` checks.
    pub fn init(options: Options, context: anytype, comptime Handlers: type) Error!MetalView {
        const C = @TypeOf(context);
        comptime cast.checkPointer(C);
        comptime cast.requireHandler(Handlers, "draw", "draw(context, Frame)");
        std.debug.assert(dispatch.isMainThread());
        std.debug.assert(std.math.isFinite(options.frame.size.width));
        std.debug.assert(std.math.isFinite(options.frame.size.height));

        const Erased = struct {
            fn draw(pointer: cast.Context, frame: Frame) void {
                Handlers.draw(cast.restore(C, pointer), frame);
            }
            fn resized(pointer: cast.Context, pixels: cg.Size) void {
                if (comptime cast.hasHandler(Handlers, "resized")) {
                    Handlers.resized(cast.restore(C, pointer), pixels);
                }
            }
            fn wantsFrame(pointer: cast.Context) bool {
                return if (comptime cast.hasHandler(Handlers, "wantsFrame"))
                    Handlers.wantsFrame(cast.restore(C, pointer))
                else
                    true;
            }
        };

        const gpu = if (options.device) |given|
            given.retain()
        else
            metal.createSystemDefaultDevice() orelse return Error.Failed;
        errdefer gpu.release();
        const queue = gpu.newCommandQueue() orelse return Error.Failed;
        errdefer queue.release();

        const metal_layer = metal.MetalLayer.new();
        metal_layer.setDevice(gpu);
        metal_layer.setPixelFormat(options.pixel_format);
        metal_layer.setFramebufferOnly(!options.readable);

        const instance = Instance.initWith("initWithFrame:", .{options.frame});
        instance.state().* = .{
            .context = cast.erase(context),
            .draw = Erased.draw,
            .resized = Erased.resized,
            .wants_frame = Erased.wantsFrame,
            .device = gpu,
            .queue = queue,
            .layer = metal_layer,
            .timing = options.timing,
        };

        // Layer-hosting: the view shows exactly this layer.
        const view = instance.into(generated.View);
        view.setLayer(metal_layer.object);
        view.setWantsLayer(true);
        instance.state().fitDrawable(instance);
        return .{ .instance = instance };
    }

    /// Stops drawing and releases the view. A window still showing it keeps
    /// its own reference.
    pub fn deinit(self: MetalView) void {
        std.debug.assert(dispatch.isMainThread());
        self.instance.state().stop();
        self.instance.release();
    }

    /// The view, for `setContentView` and `addSubview`.
    pub fn asView(self: MetalView) generated.View {
        return self.instance.into(generated.View);
    }

    pub fn layer(self: MetalView) metal.MetalLayer {
        return self.instance.state().layer.?;
    }

    pub fn device(self: MetalView) metal.Device {
        return self.instance.state().device.?;
    }

    /// Stops the frames, or starts them again: for a view with nothing to
    /// draw. A display link stops too, so that nothing runs until then; the
    /// other timings still tick, and do nothing. The view stays as it was
    /// told when it leaves its window and comes back. It can be called from
    /// `draw` and `wantsFrame`.
    pub fn setPaused(self: MetalView, is_paused: bool) void {
        std.debug.assert(dispatch.isMainThread());
        const state = self.instance.state();
        if (state.is_paused == is_paused) return;
        state.is_paused = is_paused;
        state.is_after_pause = true;
        state.setLinkPace();
        std.debug.assert(self.isPaused() == is_paused);
    }

    pub fn isPaused(self: MetalView) bool {
        return self.instance.state().is_paused;
    }

    /// How many frames to draw in a second, such as 30 in the background;
    /// null is as many as the screen shows. The system takes the nearest
    /// rate that the screen has. Only a display link follows it, which is
    /// what `Timing.automatic` uses from macOS 14.
    pub fn setFrameRate(self: MetalView, rate: ?f32) void {
        std.debug.assert(dispatch.isMainThread());
        if (rate) |frames_per_second| {
            std.debug.assert(frames_per_second > 0);
            std.debug.assert(std.math.isFinite(frames_per_second));
        }
        self.instance.state().frame_rate = rate;
        self.instance.state().setLinkPace();
    }

    /// How many frames have been drawn.
    pub fn frameCount(self: MetalView) u64 {
        return self.instance.state().frames;
    }
};

const Instance = objc.Subclass(.{
    .name = "MacZigMetalView",
    .superclass = generated.View,
}, struct {
    context: cast.Context = null,
    // R9 exception: this MAY be a stored function pointer, because it is the handler of one event,
    // set once and called at one place. It MUST NOT grow into a table that code is dispatched
    // through.
    draw: *const fn (cast.Context, MetalView.Frame) void = noDraw,
    // R9 exception: this MAY be a stored function pointer, because it is the handler of one event,
    // set once and called at one place. It MUST NOT grow into a table that code is dispatched
    // through.
    resized: *const fn (cast.Context, cg.Size) void = noResize,
    // R9 exception: this MAY be a stored function pointer, because it is the handler of one event,
    // set once and called at one place. It MUST NOT grow into a table that code is dispatched
    // through.
    wants_frame: *const fn (cast.Context) bool = alwaysWant,
    device: ?metal.Device = null,
    queue: ?metal.CommandQueue = null,
    layer: ?metal.MetalLayer = null,
    timing: MetalView.Timing = .automatic,
    ticker: ?objc.Object = null,
    /// `ticker`, which owns it, when that is a display link.
    link: ?metal.DisplayLink = null,
    forwarder: ?*Forwarder = null,
    pixels: cg.Size = .zero,
    started: f64 = 0,
    last: f64 = 0,
    frames: u64 = 0,
    is_paused: bool = false,
    /// Until the first frame after a pause, whose `delta` is 0.
    is_after_pause: bool = false,
    /// null is the screen's own.
    frame_rate: ?f32 = null,

    const Self = @This();

    fn noDraw(_: cast.Context, _: MetalView.Frame) void {}
    fn noResize(_: cast.Context, _: cg.Size) void {}
    fn alwaysWant(_: cast.Context) bool {
        return true;
    }

    // -- NSView overrides, checked against the SDK -------------------------

    pub fn @"setFrameSize:"(self: *Self, size: cg.Size) void {
        const instance = Instance.fromState(self);
        instance.object.msgSendSuper(generated.View.class(), void, "setFrameSize:", .{size});
        self.fitDrawable(instance);
    }

    pub fn viewDidChangeBackingProperties(self: *Self) void {
        self.fitDrawable(Instance.fromState(self));
    }

    pub fn viewDidMoveToWindow(self: *Self) void {
        const view = Instance.fromState(self).into(generated.View);
        if (view.window() != null) self.start(Instance.fromState(self)) else self.stop();
    }

    pub fn isOpaque(_: *Self) bool {
        return true;
    }

    // -- the loop -----------------------------------------------------------

    /// Called by the display link, or the timer standing in for it.
    pub fn @"step:"(self: *Self, _: objc.Object) void {
        std.debug.assert(dispatch.isMainThread());
        if (self.is_paused) return; // A timer ticks on, and so may a link for one more time.
        const pool = objc.AutoreleasePool.init();
        defer pool.deinit();

        const view = Instance.fromState(self).into(generated.View);
        const window = view.window() orelse return;
        if (!window.isVisible() or window.isMiniaturized()) return;
        if (!window.occlusionState().visible) return; // Behind other windows.
        if (self.pixels.width < 1 or self.pixels.height < 1) return;
        if (!self.wants_frame(self.context)) return;

        const drawable = self.layer.?.nextDrawable() orelse return;
        const now = metal.all.currentMediaTime();
        std.debug.assert(now >= self.last); // It never goes back.
        const has_delta = self.frames > 0 and !self.is_after_pause;
        const frame: MetalView.Frame = .{
            .drawable = drawable,
            .texture = drawable.texture(),
            .device = self.device.?,
            .queue = self.queue.?,
            .size = self.pixels,
            .time = now - self.started,
            .delta = if (has_delta) now - self.last else 0,
            .index = self.frames,
        };
        self.last = now;
        self.is_after_pause = false;
        self.frames += 1;
        self.draw(self.context, frame);
    }

    fn start(self: *Self, instance: Instance) void {
        std.debug.assert(dispatch.isMainThread());
        if (self.ticker != null or self.forwarder != null) return;
        std.debug.assert(self.link == null);
        self.started = metal.all.currentMediaTime();
        self.last = self.started;

        const has_view_link = instance.object.respondsTo("displayLinkWithTarget:selector:");
        if (has_corevideo and (self.timing == .core_video or (self.timing == .automatic and
            !has_view_link)))
        {
            if (Forwarder.start(instance)) |forwarder| {
                self.forwarder = forwarder;
                return;
            }
            // No display to follow: the timer below.
        }
        if (self.timing == .automatic and has_view_link) {
            self.startLink(instance);
        } else {
            self.startTimer(instance);
        }
    }

    /// macOS 14: timed to whichever display the view is on.
    fn startLink(self: *Self, instance: Instance) void {
        std.debug.assert(self.ticker == null);
        std.debug.assert(self.timing == .automatic);
        const view = instance.into(generated.View);
        const link = metal.DisplayLink.from(
            view.displayLinkWithTargetSelector(instance.object, objc.Sel.cached("step:")),
        );
        self.link = link;
        self.ticker = link.object.retain();
        self.setLinkPace();
        link.addToRunLoopForMode(mainRunLoop(), foundation.all.runLoopCommonModes());
    }

    fn startTimer(self: *Self, instance: Instance) void {
        std.debug.assert(self.ticker == null);
        std.debug.assert(self.link == null);
        const timer = objc.getClass(
            "NSTimer",
        ).?.msgSend(objc.Object, "timerWithTimeInterval:target:selector:userInfo:repeats:", .{
            @as(f64, 1.0 / 60.0),
            instance.object,
            objc.Sel.cached("step:"),
            @as(?objc.Object, null),
            true,
        });
        const modes = foundation.all.runLoopCommonModes();
        mainRunLoop().msgSend(void, "addTimer:forMode:", .{ timer, modes });
        self.ticker = timer.retain();
    }

    fn mainRunLoop() objc.Object {
        return objc.getClass("NSRunLoop").?.msgSend(objc.Object, "mainRunLoop", .{});
    }

    /// Hands the display link, if that is what ticks, what the view was told
    /// about pausing and its rate. Each new link needs it too.
    fn setLinkPace(self: *Self) void {
        const link = self.link orelse return;
        std.debug.assert(self.ticker != null);
        const rate = self.frame_rate orelse 0; // 0 is the screen's own.
        std.debug.assert(rate >= 0);
        link.setPreferredFrameRateRange(.{ .minimum = rate, .maximum = rate, .preferred = rate });
        link.setPaused(self.is_paused);
        std.debug.assert(link.isPaused() == self.is_paused);
    }

    /// Both a display link and a timer keep their target alive; stopping
    /// is what lets the view go.
    fn stop(self: *Self) void {
        std.debug.assert(dispatch.isMainThread());
        if (self.forwarder) |forwarder| {
            forwarder.stop();
            self.forwarder = null;
        }
        self.link = null;
        const ticker = self.ticker orelse return;
        self.ticker = null;
        ticker.msgSend(void, "invalidate", .{});
        ticker.release();
    }

    /// Sizes the drawable to the view in pixels, and tells the renderer.
    fn fitDrawable(self: *Self, instance: Instance) void {
        const layer = self.layer orelse return;
        const view = instance.into(generated.View);
        const points = view.bounds().size;
        const pixels = view.convertSizeToBacking(points);
        std.debug.assert(std.math.isFinite(pixels.width));
        std.debug.assert(std.math.isFinite(pixels.height));
        if (pixels.width == self.pixels.width and pixels.height == self.pixels.height) return;
        layer.setContentsScale(if (points.width > 0) pixels.width / points.width else 1);
        layer.setDrawableSize(pixels);
        self.pixels = pixels;
        self.resized(self.context, pixels);
    }

    /// Ticks from a `CVDisplayLink`, on CoreVideo's thread, forwarded to
    /// the main thread as `step:`. It never touches the view from
    /// CoreVideo's thread: the view is reached only on the main thread,
    /// through `target`, which `stop` clears there.
    const Forwarder = struct {
        link: if (has_corevideo) corevideo.DisplayLink else void,
        /// Main thread only. Null once stopped.
        target: ?Instance,
        /// A tick is on its way to the main thread; further ones are dropped.
        pending: std.atomic.Value(bool) = .init(false),

        // R3 exception: this MAY use a global allocator after setup, because AppKit decides when
        // the view enters a window and has none to pass. Each `start` MUST be freed once, by `stop`
        // or by `deliver`.
        const allocator = std.heap.smp_allocator;

        fn start(instance: Instance) ?*Forwarder {
            if (!has_corevideo) return null;
            std.debug.assert(dispatch.isMainThread());
            // Every failure here means the same: the timer stands in.
            const link = corevideo.DisplayLink.init() catch return null;
            // R3 exception: the global `allocator` above, for the reason given there.
            const forwarder = allocator.create(Forwarder) catch {
                link.deinit();
                return null;
            };
            forwarder.* = .{ .link = link, .target = instance };
            link.setCallback(forwarder, tick) catch {
                forwarder.destroy();
                return null;
            };
            link.start() catch {
                forwarder.destroy();
                return null;
            };
            return forwarder;
        }

        /// CoreVideo's thread.
        fn tick(forwarder: *Forwarder, _: if (has_corevideo) corevideo.Tick else void) void {
            comptime std.debug.assert(has_corevideo);
            if (forwarder.pending.swap(true, .acq_rel)) return;
            dispatch.Queue.main().async(forwarder, deliver);
        }

        /// The main thread.
        fn deliver(forwarder: *Forwarder) void {
            std.debug.assert(dispatch.isMainThread());
            std.debug.assert(forwarder.pending.load(.acquire)); // One is sent at a time.
            forwarder.pending.store(false, .release);
            if (forwarder.target) |instance| {
                instance.state().@"step:"(instance.object);
            } else {
                // Stopped while this was on its way; the last reference.
                allocator.destroy(forwarder);
            }
        }

        /// The main thread. Stopping the link waits for a callback that is
        /// running, so none follows; one already sent to the main queue
        /// frees the forwarder when it arrives.
        fn stop(forwarder: *Forwarder) void {
            std.debug.assert(dispatch.isMainThread());
            std.debug.assert(forwarder.target != null);
            if (has_corevideo) forwarder.link.deinit();
            forwarder.target = null;
            if (!forwarder.pending.load(.acquire)) allocator.destroy(forwarder);
        }

        fn destroy(forwarder: *Forwarder) void {
            if (has_corevideo) forwarder.link.deinit();
            allocator.destroy(forwarder);
        }
    };

    pub fn deinit(self: *Self) void {
        self.stop();
        if (self.layer) |l| l.release();
        if (self.queue) |q| q.release();
        if (self.device) |d| d.release();
    }
});
