//! The generated AppKit wrappers, and the hand-written parts built on them:
//! that all of it compiles, and that a sample does what AppKit documents.
//!
//! R8 exception: the tests of generated code MAY reflect on it, because naming each of its
//! thousands of declarations is not practical. That MUST NOT be used outside a test.

const std = @import("std");
const objc = @import("../objc/objc.zig");
const foundation = @import("../foundation/foundation.zig");
const cg = @import("../cg/cg.zig");
const appkit = @import("appkit.zig");
const generated = @import("generated.zig");

test "every generated method compiles" {
    // Taking each method's address makes the compiler analyse its body --
    // including each selector's colon count against the arguments. (Merely
    // naming it does not.) A method with a block parameter is generic, has
    // no address, and is checked only when called.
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
        }
        // Every signature table resolves -- each is a function type built
        // from the other generated types.
        if (@TypeOf(T) == type and @typeInfo(T) == .@"struct" and @hasDecl(T, "signatures")) {
            inline for (@typeInfo(T.signatures).@"struct".decl_names) |decl| {
                std.debug.assert(@typeInfo(@field(T.signatures, decl)) == .@"fn");
            }
        }
    }
}

test "option sets match the SDK's constants" {
    const mask: appkit.WindowStyleMask = .{ .titled = true, .closable = true, .resizable = true };
    // NSWindowStyleMaskTitled | Closable | Resizable
    try std.testing.expectEqual(@as(u64, 1 | 2 | 8), @backingInt(mask));
    try std.testing.expectEqual(
        @as(u64, 1 << 15),
        @backingInt(appkit.WindowStyleMask{ .full_size_content_view = true }),
    );
    try std.testing.expectEqual(@as(u64, 0), @backingInt(appkit.WindowStyleMask.borderless));
    try std.testing.expectEqual(
        @as(objc.UInteger, 2),
        @backingInt(appkit.BackingStoreType.buffered),
    );
}

test "inherited methods need no conversion, and structs and cg types come through" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    _ = appkit.Application.sharedApplication();

    const window = appkit.Window.alloc().initWithContentRectStyleMaskBackingDefer(
        .init(0, 0, 100, 100),
        .borderless,
        .buffered,
        true,
    );
    window.setReleasedWhenClosed(false);
    defer window.release();

    // NSResponder's, called on the window directly.
    try std.testing.expect(window.acceptsFirstResponder() or !window.acceptsFirstResponder());
    try std.testing.expect(window.nextResponder() == null or window.nextResponder() != null);

    // NSEdgeInsets, as a generated extern struct.
    if (appkit.Screen.mainScreen()) |screen| {
        const insets: appkit.EdgeInsets = screen.safeAreaInsets();
        try std.testing.expect(insets.top >= 0 and insets.left >= 0);
    }

    // CGColorRef comes back as cg.Color, not a bare pointer.
    const red = appkit.Color.redColor();
    const cg_color: cg.Color = red.cgColor();
    try std.testing.expectEqual(@as(cg.Float, 1), cg_color.components()[0]);
}

test "inheritance is checked at compile time" {
    // R9 exception: this test MAY make up a pointer, because it only compares it. It MUST NOT be
    // sent a message.
    const window = appkit.Window.from(.{ .value = @ptrFromInt(0x1000) });
    try std.testing.expect(window.into(appkit.Responder).object.value == window.object.value);
    try std.testing.expect(window.into(objc.Object).value == window.object.value);
    // window.into(appkit.View) would not compile.
}

test "a window, through the generated wrappers" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();

    _ = appkit.Application.sharedApplication();

    const window = appkit.Window.alloc().initWithContentRectStyleMaskBackingDefer(
        .init(100, 100, 320, 200),
        .{ .titled = true, .closable = true },
        .buffered,
        true,
    );
    // Closing would release it; this test releases it itself.
    window.setReleasedWhenClosed(false);
    defer window.release();

    window.setTitle(.literal("mac-zig test"));
    try std.testing.expect(window.title().eql(.literal("mac-zig test")));

    const style = window.styleMask();
    try std.testing.expect(style.titled and style.closable and !style.resizable);

    window.setContentSize(.init(400, 300));
    const content = window.contentRectForFrameRect(window.frame());
    try std.testing.expectEqual(@as(cg.Float, 400), content.size.width);
    try std.testing.expect(!window.isVisible());

    const view = window.contentView().?;
    try std.testing.expect(view.into(objc.Object).isKindOf(appkit.View.class()));
}

test "screens come back as a typed array" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();

    const screens = appkit.Screen.screens();
    // R10 exception: this MAY skip with no screen attached. It runs on any Mac with a display.
    if (screens.count() == 0) return error.SkipZigTest; // headless
    const main = screens.at(0).?;
    try std.testing.expect(main.frame().size.width > 0);
    try std.testing.expect(main.backingScaleFactor() >= 1);
}

// -- views that draw ------------------------------------------------------

const dispatch = @import("../dispatch/dispatch.zig");

const Swatch = objc.Subclass(.{ .name = "MacZigTestSwatch", .superclass = appkit.View }, struct {
    draws: u32 = 0,

    pub fn @"drawRect:"(self: *@This(), _: cg.Rect) void {
        self.draws += 1;
        const ctx = appkit.app.currentContext() orelse return;
        ctx.setFillColor(.rgb(1, 0, 0));
        ctx.fillRect(.init(0, 0, 10, 20)); // the bottom half of a 10x40 view
    }
});

test "a view drawn with cg, rendered offscreen" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();

    const swatch = Swatch.initWith("initWithFrame:", .{.init(0, 0, 10, 40)});
    defer swatch.release();
    const view = appkit.View.from(swatch.object);

    const rep = view.bitmapImageRepForCachingDisplayInRect(view.bounds()).?;
    view.cacheDisplayInRectToBitmapImageRep(view.bounds(), rep);
    try std.testing.expect(swatch.state().draws >= 1);

    // Image-rep rows run top to bottom; the red half is at the bottom.
    // pixelsWide is NSImageRep's, the superclass.
    const scale: objc.Integer = @divExact(rep.into(appkit.ImageRep).pixelsWide(), 10);
    const top = rep.colorAtXY(5 * scale, 5 * scale).?;
    const bottom = rep.colorAtXY(5 * scale, 35 * scale).?;
    try std.testing.expect(bottom.alphaComponent() > 0.9);
    try std.testing.expect(bottom.object.msgSend(cg.Float, "redComponent", .{}) > 0.9);
    try std.testing.expect(top.alphaComponent() < 0.1);
}

// -- running an application ----------------------------------------------

test "run launches, services the main queue, and returns on quit" {
    const Run = struct {
        did_launch: bool = false,
        dispatched: bool = false,
        refusals: u32 = 0,
        quitting: bool = false,

        pub fn launched(self: *@This()) void {
            self.did_launch = true;
            dispatch.Queue.main().after(0.05, self, onMainQueue);
        }

        fn onMainQueue(self: *@This()) void {
            self.dispatched = dispatch.isMainThread();
            appkit.app.requestQuit(); // refused once, below
            appkit.app.requestQuit(); // then allowed
        }

        pub fn shouldQuit(self: *@This()) bool {
            if (self.refusals == 0) {
                self.refusals += 1;
                return false;
            }
            return true;
        }

        pub fn willQuit(self: *@This()) void {
            self.quitting = true;
        }
    };

    var state: Run = .{};
    // No Dock icon or menu bar for a test, and nothing brought forward.
    appkit.app.run(.{ .activation_policy = .accessory, .activate = false }, &state, Run);

    // Getting here at all is the point: quitting returned rather than exited.
    try std.testing.expect(state.did_launch);
    try std.testing.expect(state.dispatched);
    try std.testing.expectEqual(@as(u32, 1), state.refusals);
    try std.testing.expect(state.quitting);
}

/// Sends this process the Apple event that asks an app to quit, as the system does.
const QuitSender = objc.Subclass(.{ .name = "MacZigTestQuitSender" }, struct {
    reason: enum { none, attribute, parameter } = .none,

    pub fn @"send:"(self: *@This(), _: ?objc.Object) void {
        const why = 0x7768793f; // 'why?'
        const log_out = 0x726c676f; // 'rlgo'
        const Descriptor = objc.getClass("NSAppleEventDescriptor").?; // Foundation has it.
        const target = Descriptor.msgSend(
            objc.Object,
            "descriptorWithProcessIdentifier:",
            .{@as(i32, std.c.getpid())},
        );
        const event = Descriptor.msgSend(
            objc.Object,
            "appleEventWithEventClass:eventID:targetDescriptor:returnID:transactionID:",
            .{ @as(u32, 0x61657674), @as(u32, 0x71756974), target, @as(i16, -1), @as(i32, 0) },
        );
        const reason = Descriptor.msgSend(
            objc.Object,
            "descriptorWithEnumCode:",
            .{@as(u32, log_out)},
        );
        switch (self.reason) {
            .none => {},
            .attribute => event.msgSend(
                void,
                "setAttributeDescriptor:forKeyword:",
                .{ reason, @as(u32, why) },
            ),
            .parameter => event.msgSend(
                void,
                "setParamDescriptor:forKeyword:",
                .{ reason, @as(u32, why) },
            ),
        }
        const no_reply: objc.UInteger = 1;
        // It is handled before this returns, whose reply says nothing more.
        _ = event.msgSend(
            ?objc.Object,
            "sendEventWithOptions:timeout:error:",
            .{ no_reply, @as(f64, 5), @as(?objc.Object, null) },
        );
    }

    /// From a timer, as the system's own come, and not from the main queue, which would then wait.
    fn sendSoon(sender: objc.Object) void {
        const modes = foundation.Array(foundation.String).init(
            &.{foundation.all.runLoopCommonModes()},
        );
        defer modes.deinit();
        sender.msgSend(void, "performSelector:withObject:afterDelay:inModes:", .{
            objc.Sel.cached("send:"), @as(?objc.Object, null), @as(f64, 0.02), modes,
        });
    }
});

test "a quit from the system can wait for its answer, and ends the process once it is yes" {
    const Answers = struct {
        sender: QuitSender,
        asked: u32 = 0,
        is_probing: bool = false,
        probed: ?generated.ApplicationTerminateReply = null,
        waited: u32 = 0,
        quits: u32 = 0,

        pub fn quitAnswer(self: *@This()) appkit.app.QuitAnswer {
            if (self.is_probing) return .yes;
            self.asked += 1;
            switch (self.asked) {
                1 => {
                    // What a yes answers AppKit, which would end this process.
                    self.is_probing = true;
                    const app = appkit.Application.sharedApplication();
                    self.probed = app.delegate().?.object.msgSend( // `run` set it.
                        generated.ApplicationTerminateReply,
                        "applicationShouldTerminate:",
                        .{app.object},
                    );
                    self.is_probing = false;
                    dispatch.Queue.main().after(0.02, self, refuse);
                    return .later;
                },
                2 => {
                    self.sendNext(.none);
                    return .no;
                },
                else => {
                    dispatch.Queue.main().after(0.02, self, agree);
                    return .later;
                },
            }
        }

        fn sendNext(self: *@This(), reason: @FieldType(QuitSender.State, "reason")) void {
            self.sender.state().reason = reason;
            QuitSender.State.sendSoon(self.sender.object);
        }

        fn refuse(self: *@This()) void {
            self.waited += 1;
            appkit.app.replyToQuit(false);
            appkit.app.replyToQuit(true); // Nothing waits for an answer now.
            self.sendNext(.parameter);
        }

        fn agree(self: *@This()) void {
            self.waited += 1;
            appkit.app.replyToQuit(true);
        }

        pub fn willQuit(self: *@This()) void {
            self.quits += 1;
        }
    };

    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    const sender = QuitSender.new();
    defer sender.release();
    var state: Answers = .{ .sender = sender };
    state.sendNext(.attribute);
    appkit.app.run(.{ .activation_policy = .accessory, .activate = false }, &state, Answers);

    // Refused twice, once late, and then, with no reason, `run` returned as it does for the menu.
    try std.testing.expectEqual(3, state.asked);
    try std.testing.expectEqual(2, state.waited);
    try std.testing.expectEqual(generated.ApplicationTerminateReply.now, state.probed);
    try std.testing.expectEqual(2, state.quits); // The first is the probe's.
}

// -- events reaching a view -----------------------------------------------

const Pad = objc.Subclass(.{ .name = "MacZigTestPad", .superclass = appkit.View }, struct {
    last_click: ?cg.Point = null,
    last_key: ?c_ushort = null,

    pub fn @"mouseDown:"(self: *@This(), event: appkit.Event) void {
        const view = appkit.View.from(Pad.fromState(self).object);
        self.last_click = view.convertPointFromView(event.locationInWindow(), null);
    }

    pub fn @"keyDown:"(self: *@This(), event: appkit.Event) void {
        self.last_key = event.keyCode();
    }

    pub fn acceptsFirstResponder(_: *@This()) bool {
        return true;
    }

    /// Without this, a click on a window that is not active only
    /// activates it; the view never hears about it.
    pub fn @"acceptsFirstMouse:"(_: *@This(), _: ?appkit.Event) bool {
        return true;
    }
});

test "mouse and key events reach a view through the window" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    _ = appkit.Application.sharedApplication();

    const window = appkit.Window.alloc().initWithContentRectStyleMaskBackingDefer(
        .init(0, 0, 200, 100),
        .borderless,
        .buffered,
        false,
    );
    window.setReleasedWhenClosed(false);
    defer window.release();

    const pad = Pad.initWith("initWithFrame:", .{.init(0, 0, 200, 100)});
    defer pad.release();
    const view = appkit.View.from(pad.object);
    window.setContentView(view);
    try std.testing.expect(window.makeFirstResponder(view.into(appkit.Responder)));

    // A window that is not on screen drops mouse events, so this one is
    // ordered in -- fully transparent, so nothing appears.
    window.setAlphaValue(0);
    window.orderFront(null);
    defer window.orderOut(null);

    // Built by hand and handed to the window: no real input is involved,
    // so the user's own mouse and keyboard are left alone.
    const click = appkit.event.mouse(.{
        .type = .left_mouse_down,
        .location = .init(30, 40),
        .window_number = window.windowNumber(),
    }).?;
    window.sendEvent(click);
    try std.testing.expectEqual(cg.Point.init(30, 40), pad.state().last_click.?);

    const key = appkit.event.key(.{
        .type = .key_down,
        .key_code = 53,
        .characters = .literal("\x1b"),
        .window_number = window.windowNumber(),
    }).?;
    window.sendEvent(key);
    try std.testing.expectEqual(@as(?c_ushort, 53), pad.state().last_key);
}

// -- Metal on screen -----------------------------------------------------

// R8 exception: the feature flags MAY choose what is compiled, because a dependent links only
// the frameworks it asks for. Each flag MUST also be listed in README's "Build options".
const build_options = @import("mac_build_options");
const raw = @import("mac_raw");

/// `MetalView.Timing`, or its names alone in a build without Metal, whose
/// tests are skipped.
const Timing = if (build_options.metal)
    appkit.MetalView.Timing
else
    enum { automatic, core_video, timer };

test "a MetalView draws frames from its display link" {
    try drawsFrames(.automatic);
}

test "a MetalView draws frames from CoreVideo's display link" {
    // Without -Dcorevideo this falls back to the timer, which is still worth running.
    try drawsFrames(.core_video);
}

test "a MetalView draws frames from a timer" {
    try drawsFrames(.timer);
}

test "a MetalView freed with a CoreVideo tick still on its way is left alone by it" {
    // R10 exception: this MAY skip when the build leaves Metal or CoreVideo out. `zig build test`
    // links every framework by default, so it runs there.
    if (!build_options.metal or !build_options.corevideo) return error.SkipZigTest;
    const metal = @import("../metal/metal.zig");
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    _ = appkit.Application.sharedApplication();
    // R10 exception: this MAY skip without a Metal device, because there is nothing to run it on.
    // It runs on any Mac with a GPU; only a virtual machine without one skips it.
    if (metal.createSystemDefaultDevice()) |device| device.release() else return error.SkipZigTest;

    const Nothing = struct {
        pub fn draw(_: *@This(), _: appkit.MetalView.Frame) void {}
    };
    var nothing: Nothing = .{};
    for (0..5) |_| {
        const view = try appkit.MetalView.init(
            .{ .frame = .init(0, 0, 16, 16), .timing = .core_video },
            &nothing,
            Nothing,
        );
        const window = appkit.Window.alloc().initWithContentRectStyleMaskBackingDefer(
            .init(0, 0, 16, 16),
            .borderless,
            .buffered,
            false,
        );
        window.setReleasedWhenClosed(false);
        window.setContentView(view.asView());
        window.setAlphaValue(0);
        window.orderFront(null);
        // Long enough for CoreVideo to tick and post to the main queue, but
        // the main queue is not run before the view goes.
        try std.Io.sleep(std.testing.io, .fromMilliseconds(40), .awake);
        window.orderOut(null);
        window.setContentView(null);
        window.release();
        view.deinit();
    }
    // Now deliver whatever was posted: it must find the views gone. Why the
    // run loop stopped says nothing about that.
    _ = raw.CFRunLoopRunInMode(raw.kCFRunLoopDefaultMode, 0.1, 0);
}

/// What `drawsFrames` saw: the frames drawn, their size, and whether time went forward.
const FrameCounter = struct {
    frames: u32 = 0,
    last_size: cg.Size = .zero,
    resizes: u32 = 0,
    increasing_time: bool = true,
    last_time: f64 = -1,

    pub fn draw(self: *@This(), frame: appkit.MetalView.Frame) void {
        self.frames += 1;
        self.last_size = frame.size;
        if (frame.time < self.last_time) self.increasing_time = false;
        self.last_time = frame.time;
        const commands = frame.queue.commandBuffer().?;
        const encoder = commands.renderCommandEncoderWithDescriptor(
            frame.renderPass(@import("../metal/metal.zig").clearColor(0, 1, 0, 1)),
        ).?;
        encoder.endEncoding();
        frame.present(commands);
    }

    pub fn resized(self: *@This(), _: cg.Size) void {
        self.resizes += 1;
    }
};

/// Skips a test of `MetalView` where there is nothing to draw with.
fn needMetal() !void {
    // R10 exception: this MAY skip when the build leaves Metal out. `zig build test`
    // links every framework by default, so it runs there.
    if (!build_options.metal) return error.SkipZigTest;
    const metal = @import("../metal/metal.zig");
    // R10 exception: this MAY skip without a Metal device, because there is nothing to run it on.
    // It runs on any Mac with a GPU; only a virtual machine without one skips it.
    if (metal.createSystemDefaultDevice()) |device| device.release() else return error.SkipZigTest;
}

fn drawsFrames(timing: Timing) !void {
    try needMetal();
    if (!build_options.metal) return;
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    _ = appkit.Application.sharedApplication();

    var counter: FrameCounter = .{};

    const view = try appkit.MetalView.init(
        .{ .frame = .init(0, 0, 64, 32), .timing = timing },
        &counter,
        FrameCounter,
    );
    defer view.deinit();
    try std.testing.expect(counter.resizes >= 1);

    // On screen, so the display link runs -- transparent, so nothing shows.
    const window = createClearWindow(view.asView());
    defer window.release();
    defer window.orderOut(null);
    try waitUntilVisible(window, true);

    runLoopFor(0.5);

    try std.testing.expect(counter.frames >= 3);
    try std.testing.expect(counter.increasing_time);
    // Pixels, not points: at least the view's size, more on a Retina screen.
    try std.testing.expect(counter.last_size.width >= 64 and counter.last_size.height >= 32);
    try std.testing.expectEqual(counter.last_size.width / 64, counter.last_size.height / 32);
    try std.testing.expectEqual(@as(u64, counter.frames), view.frameCount());
}

/// Draws, and pauses or refuses a frame when a test asks it to.
const PausingRenderer = struct {
    view: ?appkit.MetalView = null,
    frames: u32 = 0,
    asked: u32 = 0,
    is_wanted: bool = true,
    pauses_in_draw: bool = false,
    last_time: f64 = -1,
    last_delta: f64 = -1,
    has_gone_back: bool = false,

    pub fn wantsFrame(self: *@This()) bool {
        self.asked += 1;
        return self.is_wanted;
    }

    pub fn draw(self: *@This(), frame: appkit.MetalView.Frame) void {
        self.frames += 1;
        if (frame.time < self.last_time) self.has_gone_back = true;
        self.last_time = frame.time;
        self.last_delta = frame.delta;
        if (self.pauses_in_draw) self.view.?.setPaused(true); // Set before the first frame.
        frame.present(frame.queue.commandBuffer().?); // A queue that was made has buffers.
    }
};

/// Above the windows of apps, which would cover a test's and stop its frames.
const level_above_apps: objc.Integer = 25; // NSStatusWindowLevel

/// A place on the screen for this process's windows. Several test programs run at once, and one
/// that covers another's windows would stop their frames.
fn ownPlace() cg.Rect {
    const columns = 16;
    const rows = 10;
    const slot: u32 = @intCast(@mod(std.c.getpid(), columns * rows));
    const column: f64 = @floatFromInt(slot % columns);
    const row: f64 = @floatFromInt(slot / columns);
    return .init(20 + column * 70, 60 + row * 40, 64, 32);
}

/// A window that nobody sees, on screen all the same, so that its view is given frames.
fn createClearWindow(view: appkit.View) appkit.Window {
    const window = appkit.Window.alloc().initWithContentRectStyleMaskBackingDefer(
        ownPlace(),
        .borderless,
        .buffered,
        false,
    );
    window.setReleasedWhenClosed(false);
    window.setContentView(view);
    window.setAlphaValue(0);
    showInEverySpace(window);
    return window;
}

/// Whoever is at the Mac may go to another Space, or to an app that fills the screen.
fn showInEverySpace(window: appkit.Window) void {
    window.setLevel(level_above_apps);
    window.setCollectionBehavior(.{
        .can_join_all_spaces = true,
        .stationary = true,
        .full_screen_auxiliary = true,
    });
    window.orderFrontRegardless();
}

/// The window server says so some time after a window is ordered in, or covered.
fn waitUntilVisible(window: appkit.Window, is_visible: bool) !void {
    const tries_max = 100; // 5 s, for a Mac that is busy.
    for (0..tries_max) |_| {
        if (window.occlusionState().visible == is_visible) return;
        runLoopFor(0.05);
    }
    return error.TestWindowNeverChanged;
}

/// The same, once it has held for a while. A window that was just covered is told for about half a
/// second, by turns, that it can be seen and that it cannot.
fn waitUntilSettled(window: appkit.Window, is_visible: bool) !void {
    const tries_max = 100;
    const steady_min = 15; // 0.75 s.
    var steady: u32 = 0;
    for (0..tries_max) |_| {
        steady = if (window.occlusionState().visible == is_visible) steady + 1 else 0;
        if (steady > steady_min) return;
        runLoopFor(0.05);
    }
    return error.TestWindowNeverChanged;
}

/// Handles events as `NSApplication.run` does: AppKit notes that a window is covered only then.
fn runLoopFor(seconds: f64) void {
    const app = appkit.Application.sharedApplication();
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    const end = foundation.all.Date.dateWithTimeIntervalSinceNow(seconds);
    const any: generated.EventMask = @bitCast(@as(u64, std.math.maxInt(u64)));
    const events_max = 10_000;
    for (0..events_max) |_| {
        const event = app.nextEventMatchingMaskUntilDateInModeDequeue(
            any,
            end.object,
            foundation.all.defaultRunLoopMode(),
            true,
        ) orelse return; // Out of time.
        app.sendEvent(event);
    }
}

/// Calls `check` with a view of each timing in a window of its own.
fn withEachTiming(
    comptime check: fn (appkit.MetalView, appkit.Window, *PausingRenderer) anyerror!void,
) !void {
    try needMetal();
    if (!build_options.metal) return;
    _ = appkit.Application.sharedApplication();
    for ([_]Timing{ .automatic, .core_video, .timer }) |timing| {
        const pool = objc.AutoreleasePool.init();
        defer pool.deinit();
        var renderer: PausingRenderer = .{};
        const options: appkit.MetalView.Options = .{
            .frame = .init(0, 0, 64, 32),
            .timing = timing,
        };
        const view = try appkit.MetalView.init(options, &renderer, PausingRenderer);
        defer view.deinit();
        renderer.view = view;
        const window = createClearWindow(view.asView());
        defer window.release();
        defer window.setContentView(null);
        defer window.orderOut(null);
        errdefer std.debug.print("with the timing {t}\n", .{timing});
        try waitUntilVisible(window, true);
        renderer = .{ .view = view };
        try check(view, window, &renderer);
    }
}

test "a paused MetalView draws nothing, and draws again afterwards" {
    try withEachTiming(struct {
        fn check(view: appkit.MetalView, _: appkit.Window, renderer: *PausingRenderer) !void {
            try std.testing.expect(!view.isPaused());
            const earlier = view.frameCount(); // While the window came up.
            runLoopFor(0.25);
            try std.testing.expect(renderer.frames >= 3);

            view.setPaused(true);
            view.setPaused(true); // The same again changes nothing.
            try std.testing.expect(view.isPaused());
            const frames = renderer.frames;
            const asked = renderer.asked;
            const time = renderer.last_time;
            runLoopFor(0.25);
            try std.testing.expectEqual(frames, renderer.frames);
            try std.testing.expectEqual(asked, renderer.asked);

            // The first frame has no delta, and the time went on without it.
            renderer.pauses_in_draw = true;
            view.setPaused(false);
            runLoopFor(0.25);
            try std.testing.expectEqual(frames + 1, renderer.frames);
            try std.testing.expectEqual(0, renderer.last_delta);
            try std.testing.expect(renderer.last_time >= time + 0.2);

            // It paused itself in that frame, which is safe, and can go on from there.
            try std.testing.expect(view.isPaused());
            renderer.pauses_in_draw = false;
            view.setPaused(false);
            runLoopFor(0.25);
            try std.testing.expect(renderer.frames >= frames + 4);
            try std.testing.expect(renderer.last_delta > 0);
            try std.testing.expect(!renderer.has_gone_back);
            try std.testing.expectEqual(earlier + renderer.frames, view.frameCount());
        }
    }.check);
}

test "a MetalView paused out of its window stays paused when it is put back" {
    try withEachTiming(struct {
        fn check(view: appkit.MetalView, window: appkit.Window, renderer: *PausingRenderer) !void {
            view.setPaused(true);
            window.setContentView(null);
            window.setContentView(view.asView());
            try std.testing.expect(view.isPaused());
            runLoopFor(0.25);
            try std.testing.expectEqual(0, renderer.frames);

            // And one that goes on while it is out draws when it is back.
            window.setContentView(null);
            view.setPaused(false);
            window.setContentView(view.asView());
            runLoopFor(0.25);
            try std.testing.expect(renderer.frames >= 3);
        }
    }.check);
}

test "a MetalView draws only the frames that are wanted" {
    try withEachTiming(struct {
        fn check(view: appkit.MetalView, _: appkit.Window, renderer: *PausingRenderer) !void {
            renderer.is_wanted = false;
            const earlier = view.frameCount(); // While the window came up.
            runLoopFor(0.25);
            try std.testing.expect(renderer.asked >= 3);
            try std.testing.expectEqual(0, renderer.frames);
            try std.testing.expectEqual(earlier, view.frameCount());
            renderer.is_wanted = true;
            runLoopFor(0.25);
            try std.testing.expect(renderer.frames >= 3);
        }
    }.check);
}

test "a MetalView behind another window is not asked for frames" {
    try withEachTiming(struct {
        fn check(_: appkit.MetalView, window: appkit.Window, renderer: *PausingRenderer) !void {
            runLoopFor(0.25);
            try std.testing.expect(renderer.frames >= 3);

            const cover = appkit.Window.alloc().initWithContentRectStyleMaskBackingDefer(
                window.frame(),
                .borderless,
                .buffered,
                false,
            );
            defer cover.release();
            cover.setReleasedWhenClosed(false);
            cover.setBackgroundColor(appkit.Color.blackColor());
            showInEverySpace(cover);
            try waitUntilSettled(window, false);
            const asked = renderer.asked;
            runLoopFor(0.25);
            try std.testing.expectEqual(asked, renderer.asked);

            cover.orderOut(null);
            runLoopFor(0.6);
            try std.testing.expect(renderer.asked > asked);
        }
    }.check);
}

test "a MetalView keeps its frame rate out of its window, and gives it up again" {
    try withEachTiming(struct {
        fn check(view: appkit.MetalView, window: appkit.Window, renderer: *PausingRenderer) !void {
            window.setContentView(null);
            view.setFrameRate(10);
            window.setContentView(view.asView());
            runLoopFor(0.3); // Until the window shows.
            const before = renderer.frames;
            runLoopFor(0.6);
            const slow = renderer.frames - before;
            view.setFrameRate(null);
            runLoopFor(0.6);
            const fast = renderer.frames - before - slow;
            // The other timings keep their own rate.
            if (view.instance.state().link != null) {
                try std.testing.expect(slow >= 3 and slow <= 9);
                try std.testing.expect(fast > slow * 2);
            } else {
                try std.testing.expect(slow > 12 and fast > 12);
            }
        }
    }.check);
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

test "AppKit's constants and functions, called" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    try std.testing.expect(appkit.all.appKitVersionNumber() > 2000);
    try std.testing.expect(
        appkit.all.windowWillCloseNotification().eql(.literal("NSWindowWillCloseNotification")),
    );
}

test "a screen says how fast it refreshes, and how bright it gets" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    // R10 exception: this MAY skip with no screen attached. It runs on any Mac with a display.
    const screen = appkit.Screen.mainScreen() orelse return error.SkipZigTest; // headless

    try std.testing.expect(screen.maximumFramesPerSecond() > 0);
    try std.testing.expect(screen.minimumRefreshInterval() <= screen.maximumRefreshInterval());
    try std.testing.expect(screen.displayUpdateGranularity() >= 0);
    try std.testing.expect(screen.lastDisplayUpdateTimestamp() >= 0);
    try std.testing.expect(screen.maximumExtendedDynamicRangeColorComponentValue() >= 1);
    try std.testing.expect(screen.maximumPotentialExtendedDynamicRangeColorComponentValue() >= 1);
    // 0 on a screen that cannot render to a reference.
    try std.testing.expect(screen.maximumReferenceExtendedDynamicRangeColorComponentValue() >= 0);
}

test "a window and its view take an appearance, and say which they use" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    const app = appkit.Application.sharedApplication();
    const dark_name = appkit.all.appearanceNameDarkAqua();
    const dark = appkit.Appearance.appearanceNamed(dark_name).?; // The system has it.
    try std.testing.expect(dark.name().eql(dark_name));

    const window = appkit.Window.alloc().initWithContentRectStyleMaskBackingDefer(
        .init(0, 0, 32, 32),
        .borderless,
        .buffered,
        true,
    );
    window.setReleasedWhenClosed(false);
    defer window.release();
    const view = window.contentView().?; // A window makes itself one.
    try std.testing.expectEqual(null, window.appearance());

    window.setAppearance(dark);
    try std.testing.expect(window.appearance().?.name().eql(dark_name));
    try std.testing.expect(window.effectiveAppearance().name().eql(dark_name));
    try std.testing.expect(view.effectiveAppearance().name().eql(dark_name)); // From its window.

    const light_name = appkit.all.appearanceNameAqua();
    view.setAppearance(appkit.Appearance.appearanceNamed(light_name));
    try std.testing.expect(view.effectiveAppearance().name().eql(light_name));
    try std.testing.expect(app.effectiveAppearance().name().length() > 0);
}

test "a view keeps the tracking areas it is given" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    const view = appkit.View.alloc().initWithFrame(.init(0, 0, 40, 30));
    defer view.release();
    const options: appkit.TrackingAreaOptions = .{
        .mouse_entered_and_exited = true,
        .mouse_moved = true,
        .active_always = true,
        .in_visible_rect = true,
    };
    // NSTrackingMouseEnteredAndExited | MouseMoved | ActiveAlways | InVisibleRect
    try std.testing.expectEqual(@as(u64, 0x01 | 0x02 | 0x80 | 0x200), @backingInt(options));
    const area = appkit.TrackingArea.alloc().initWithRectOptionsOwnerUserInfo(
        .init(1, 2, 3, 4),
        options,
        view.object,
        null,
    );
    defer area.release();
    try std.testing.expectEqual(cg.Rect.init(1, 2, 3, 4), area.rect());
    try std.testing.expectEqual(options, area.options());

    view.addTrackingArea(area);
    const areas = view.trackingAreas(); // foundation.Array(appkit.TrackingArea)
    try std.testing.expectEqual(1, areas.count());
    try std.testing.expect(areas.at(0).?.owner().?.eql(view.object));
    view.removeTrackingArea(area);
    try std.testing.expectEqual(0, view.trackingAreas().count());
}

test "glass is there from macOS 26, and asking about it is safe before" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    const version = foundation.all.ProcessInfo.processInfo().operatingSystemVersion();
    const has_glass = version.major_version >= 26;
    try std.testing.expectEqual(has_glass, appkit.GlassEffectView.classExists());
    try std.testing.expectEqual(has_glass, appkit.GlassEffectContainerView.classExists());
    try std.testing.expect(appkit.View.classExists());
    if (!has_glass) return; // There is none to make.

    _ = appkit.Application.sharedApplication();
    const window = appkit.Window.alloc().initWithContentRectStyleMaskBackingDefer(
        .init(0, 0, 64, 48),
        .borderless,
        .buffered,
        true,
    );
    window.setReleasedWhenClosed(false);
    defer window.release();
    const inside = appkit.View.alloc().initWithFrame(.init(0, 0, 64, 48));
    defer inside.release();

    const glass = appkit.GlassEffectView.alloc().initWithFrame(.init(0, 0, 64, 48));
    defer glass.release();
    glass.setContentView(inside);
    glass.setCornerRadius(12);
    glass.setStyle(.clear);
    glass.setTintColor(appkit.Color.clearColor());
    try std.testing.expect(glass.contentView().?.object.eql(inside.object));
    try std.testing.expectEqual(12, glass.cornerRadius());
    try std.testing.expectEqual(appkit.GlassEffectViewStyle.clear, glass.style());
    try std.testing.expect(glass.tintColor() != null);

    const view = glass.into(appkit.View);
    window.setContentView(view);
    try std.testing.expect(window.contentView().?.object.eql(view.object));
}

test "a subclass is made with its superclass's initialisers, and stays itself" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    const pad = Pad.initWith("initWithFrame:", .{.init(1, 2, 30, 40)});
    defer pad.release();
    try std.testing.expect(@TypeOf(pad) == Pad);
    try std.testing.expectEqual(null, pad.state().last_click); // Its defaults are in place.
    try std.testing.expectEqual(cg.Rect.init(1, 2, 30, 40), pad.into(appkit.View).frame());

    // Declared by an ancestor, with nothing to pass.
    const plain = Pad.initWith("init", .{});
    defer plain.release();
    try std.testing.expect(plain.object.isKindOf(appkit.View.class()));

    // One that can fail in the SDK can fail here.
    const Coded = @TypeOf(Pad.initWith("initWithCoder:", .{pad.object}));
    try std.testing.expect(Coded == ?Pad);
}

test "events made by hand carry what they were given, and defaults for the rest" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    const drag = appkit.event.mouse(.{
        .type = .right_mouse_dragged,
        .location = .init(3, 4),
        .modifiers = .{ .shift = true },
        .timestamp = 2.5,
        .event_number = 9,
        .click_count = 2,
        .pressure = 0.5,
    }).?;
    try std.testing.expectEqual(appkit.EventType.right_mouse_dragged, drag.type());
    try std.testing.expectEqual(cg.Point.init(3, 4), drag.locationInWindow());
    try std.testing.expect(drag.modifierFlags().shift);
    try std.testing.expect(!drag.modifierFlags().command);
    try std.testing.expectEqual(2.5, drag.timestamp());
    try std.testing.expectEqual(9, drag.eventNumber());
    try std.testing.expectEqual(2, drag.clickCount());
    try std.testing.expectEqual(0.5, drag.pressure());

    const held = appkit.event.key(.{
        .type = .key_down,
        .key_code = 0,
        .characters = .literal("A"),
        .characters_ignoring_modifiers = .literal("a"),
        .is_repeat = true,
    }).?;
    try std.testing.expect(held.characters().?.eql(.literal("A")));
    try std.testing.expect(held.charactersIgnoringModifiers().?.eql(.literal("a")));
    try std.testing.expect(held.isARepeat());
    const up = appkit.event.key(.{ .type = .key_up, .key_code = 7, .characters = .literal("x") }).?;
    try std.testing.expect(up.charactersIgnoringModifiers().?.eql(.literal("x")));
    try std.testing.expectEqual(7, up.keyCode());
    const shift = appkit.event.key(.{ .type = .flags_changed, .key_code = 56 }).?;
    try std.testing.expectEqual(appkit.EventType.flags_changed, shift.type());

    const left = appkit.event.enterExit(.{ .type = .mouse_exited, .tracking_number = 5 }).?;
    try std.testing.expectEqual(appkit.EventType.mouse_exited, left.type());
    try std.testing.expectEqual(5, left.trackingNumber());
}

test "a pasteboard gives back a string, and counts its changes" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    // One of the test's own: writing to the general one would lose what the user copied.
    const board = appkit.Pasteboard.pasteboardWithUniqueName();
    defer board.releaseGlobally();
    const text_type = appkit.all.pasteboardTypeString();
    try std.testing.expectEqual(null, board.stringForType(text_type));

    const before = board.changeCount();
    const cleared = board.clearContents();
    try std.testing.expect(cleared > before);
    try std.testing.expect(board.setStringForType(.literal("mac-zig \u{1f600}"), text_type));
    const text = board.stringForType(text_type).?; // It was just written.
    try std.testing.expect(text.eql(.literal("mac-zig \u{1f600}")));
    try std.testing.expectEqual(cleared, board.changeCount()); // Clearing counts, not writing.

    try std.testing.expect(appkit.Pasteboard.generalPasteboard().changeCount() >= 0);
}

// -- typing ---------------------------------------------------------------

/// The least a view needs to take typed text: what is typed goes at the end, and marked text is
/// what an input method has not finished with.
const Field = objc.Subclass(.{
    .name = "MacZigTestField",
    .superclass = appkit.View,
    .protocols = .{appkit.TextInputClient},
}, struct {
    typed: [32]u8 = undefined,
    typed_length: usize = 0,
    marked: objc.Range = no_range,
    replaced: objc.Range = no_range,
    command: ?objc.Sel = null,

    const State = @This();
    const no_range: objc.Range = .{ .location = objc.Range.not_found, .length = 0 };

    pub fn acceptsFirstResponder(_: *State) bool {
        return true;
    }

    pub fn @"keyDown:"(self: *State, event: appkit.Event) void {
        const view = Field.fromState(self).into(appkit.View);
        const events = foundation.Array(appkit.Event).init(&.{event});
        defer events.deinit();
        view.interpretKeyEvents(events);
    }

    pub fn @"insertText:replacementRange:"(
        self: *State,
        string: objc.Object,
        replaced: objc.Range,
    ) void {
        const text = foundation.textOf(string).?; // The protocol allows only the two.
        const bytes = text.utf8();
        @memcpy(self.typed[self.typed_length..][0..bytes.len], bytes);
        self.typed_length += bytes.len;
        self.replaced = replaced;
        self.marked = no_range;
    }

    pub fn @"setMarkedText:selectedRange:replacementRange:"(
        self: *State,
        string: objc.Object,
        _: objc.Range,
        replaced: objc.Range,
    ) void {
        const text = foundation.textOf(string).?; // The protocol allows only the two.
        self.marked = .{ .location = self.typed_length, .length = text.length() };
        self.replaced = replaced;
    }

    pub fn unmarkText(self: *State) void {
        self.marked = no_range;
    }

    pub fn selectedRange(self: *State) objc.Range {
        return .{ .location = self.typed_length, .length = 0 };
    }

    pub fn markedRange(self: *State) objc.Range {
        return self.marked;
    }

    pub fn hasMarkedText(self: *State) bool {
        return self.marked.found();
    }

    pub fn @"attributedSubstringForProposedRange:actualRange:"(
        _: *State,
        _: objc.Range,
        _: ?*objc.Range,
    ) ?foundation.AttributedString {
        return null;
    }

    pub fn validAttributesForMarkedText(_: *State) foundation.Array(objc.Object) {
        return foundation.Array(objc.Object).init(&.{}).autorelease();
    }

    pub fn @"firstRectForCharacterRange:actualRange:"(
        self: *State,
        range: objc.Range,
        actual: ?*objc.Range,
    ) cg.Rect {
        const location = @min(range.location, self.typed_length);
        if (actual) |out| out.* = .{ .location = location, .length = 0 };
        return .init(@floatFromInt(location * 10), 0, 10, 20);
    }

    pub fn @"characterIndexForPoint:"(_: *State, _: cg.Point) objc.UInteger {
        return objc.Range.not_found;
    }

    pub fn @"doCommandBySelector:"(self: *State, selector: objc.Sel) void {
        self.command = selector;
    }
});

test "a view takes typed text, marked text and commands" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    _ = appkit.Application.sharedApplication();

    const window = appkit.Window.alloc().initWithContentRectStyleMaskBackingDefer(
        .init(0, 0, 200, 100),
        .borderless,
        .buffered,
        false,
    );
    window.setReleasedWhenClosed(false);
    defer window.release();
    const field = Field.initWith("initWithFrame:", .{.init(0, 0, 200, 100)});
    defer field.release();
    const view = field.into(appkit.View);
    window.setContentView(view);
    try std.testing.expect(window.makeFirstResponder(view.into(appkit.Responder)));

    // Through AppKit: the key becomes text, or the command that it is bound to.
    window.sendEvent(appkit.event.key(.{
        .type = .key_down,
        .key_code = 0,
        .characters = .literal("a"),
        .window_number = window.windowNumber(),
    }).?);
    const state = field.state();
    try std.testing.expectEqualStrings("a", state.typed[0..state.typed_length]);
    window.sendEvent(appkit.event.key(.{
        .type = .key_down,
        .key_code = 36,
        .characters = .literal("\r"),
        .window_number = window.windowNumber(),
    }).?);
    try std.testing.expect(state.command.?.eql(objc.sel("insertNewline:")));

    // As an input method calls it, with a string and with an attributed one.
    const client = field.into(appkit.TextInputClient);
    const plain = foundation.String.literal("e");
    client.setMarkedTextSelectedRangeReplacementRange(
        plain.object,
        .{ .location = 1, .length = 0 },
        .{ .location = objc.Range.not_found, .length = 0 },
    );
    try std.testing.expect(client.hasMarkedText());
    try std.testing.expectEqual(objc.Range{ .location = 1, .length = 1 }, client.markedRange());
    const accented = foundation.AttributedString.alloc().initWithString(.literal("\u{e9}"));
    defer accented.release();
    client.insertTextReplacementRange(accented.object, .{ .location = 1, .length = 1 });
    try std.testing.expect(!client.hasMarkedText());
    try std.testing.expectEqualStrings("a\u{e9}", state.typed[0..state.typed_length]);
    try std.testing.expectEqual(objc.Range{ .location = 1, .length = 1 }, state.replaced);

    const first: objc.Range = .{ .location = 1, .length = 1 };
    var actual: objc.Range = undefined;
    const rect = client.firstRectForCharacterRangeActualRange(first, &actual);
    try std.testing.expectEqual(cg.Rect.init(10, 0, 10, 20), rect);
    try std.testing.expectEqual(objc.Range{ .location = 1, .length = 0 }, actual);
    const unasked = client.firstRectForCharacterRangeActualRange(first, null);
    try std.testing.expectEqual(rect, unasked);

    const context = view.inputContext().?; // AppKit makes one for a text input client.
    try std.testing.expectEqual(field.object.value, context.client().object.value);
    context.invalidateCharacterCoordinates();
    context.discardMarkedText();
}

// -- dragging -------------------------------------------------------------

/// Stands in for what AppKit tells a view of a drag, which only a real one makes.
const Drag = objc.Subclass(.{
    .name = "MacZigTestDrag",
    .protocols = .{appkit.DraggingInfo},
}, struct {
    pasteboard: ?appkit.Pasteboard = null,

    const State = @This();

    pub fn draggingLocation(_: *State) cg.Point {
        return .init(3, 4);
    }

    pub fn draggingPasteboard(self: *State) appkit.Pasteboard {
        return self.pasteboard.?; // The test sets it first.
    }

    pub fn draggingSourceOperationMask(_: *State) appkit.all.DragOperation {
        return .{ .copy = true, .move = true };
    }

    pub fn draggingSource(_: *State) ?objc.Object {
        return null;
    }
});

/// Takes strings that are dropped on it.
const Target = objc.Subclass(.{
    .name = "MacZigTestTarget",
    .superclass = appkit.View,
    .protocols = .{appkit.DraggingDestination},
}, struct {
    at: cg.Point = .init(0, 0),
    dropped: [16]u8 = undefined,
    dropped_length: usize = 0,
    is_over: bool = false,

    const State = @This();

    pub fn @"draggingEntered:"(
        self: *State,
        drag: appkit.DraggingInfo,
    ) appkit.all.DragOperation {
        self.is_over = true;
        self.at = drag.draggingLocation();
        return if (drag.draggingSourceOperationMask().copy) .{ .copy = true } else .none;
    }

    pub fn @"draggingExited:"(self: *State, _: ?appkit.DraggingInfo) void {
        self.is_over = false;
    }

    pub fn @"performDragOperation:"(self: *State, drag: appkit.DraggingInfo) bool {
        const text = drag.draggingPasteboard().stringForType(
            appkit.all.pasteboardTypeString(),
        ) orelse return false;
        const bytes = text.utf8();
        @memcpy(self.dropped[0..bytes.len], bytes);
        self.dropped_length = bytes.len;
        return true;
    }
});

// Sends a drag to a view as AppKit does, through the protocols' own wrappers, with a pasteboard of
// its own so that the user's stays as it is.
test "a view hears of a drag and what is dropped" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    const pasteboard = appkit.Pasteboard.pasteboardWithUniqueName();
    defer pasteboard.releaseGlobally();
    _ = pasteboard.clearContents();
    const text = try foundation.String.init("dragged");
    defer text.deinit();
    try std.testing.expect(
        pasteboard.setStringForType(text, appkit.all.pasteboardTypeString()),
    );

    const drag = Drag.new();
    defer drag.release();
    drag.state().pasteboard = pasteboard;
    const view = Target.initWith("initWithFrame:", .{cg.Rect.init(0, 0, 10, 10)});
    defer view.release();
    const info: appkit.DraggingInfo = .from(drag.object);
    const target: appkit.DraggingDestination = .from(view.object);

    try std.testing.expectEqual(
        appkit.all.DragOperation{ .copy = true },
        target.draggingEntered(info),
    );
    try std.testing.expectEqual(cg.Point.init(3, 4), view.state().at);
    try std.testing.expect(view.state().is_over);
    try std.testing.expect(target.performDragOperation(info));
    try std.testing.expectEqualStrings(
        "dragged",
        view.state().dropped[0..view.state().dropped_length],
    );
    try std.testing.expectEqual(null, info.draggingSource());
    target.draggingExited(null);
    try std.testing.expect(!view.state().is_over);
}
