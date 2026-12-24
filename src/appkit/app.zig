//! Running an AppKit application from Zig -- the part a nib and
//! `NSApplicationMain` would do, written out.
//!
//! ```zig
//! pub fn main() !void {
//!     var state: State = .{};
//!     defer state.deinit();                 // runs: `run` returns on Quit
//!
//!     appkit.app.run(.{ .name = "Demo" }, &state, struct {
//!         pub fn launched(s: *State) void {
//!             s.window = makeWindow();
//!         }
//!     });
//! }
//! ```
//!
//! `run` makes the shared `NSApplication`, gives it a menu bar with the
//! standard application and window menus, installs a delegate, and runs
//! the event loop on the calling thread -- which must be the main thread.
//!
//! ## Quitting returns
//!
//! In Objective-C, quitting calls `exit()` from inside `-[NSApp terminate:]`,
//! so nothing after the event loop runs. Here the delegate turns every
//! route to quitting of your own -- the Quit menu item, the Dock, the last
//! window closing -- into a stop of the event loop instead, and `run`
//! returns. Your `defer`s run.
//!
//! Logging out, restarting and shutting down are not like that. To macOS a
//! stopped loop is a refusal, which cancels them for every app. So then
//! AppKit ends the process after `willQuit`, `run` never returns, and
//! nothing after it runs: save what must be saved in `willQuit`. While a
//! sheet or a modal window is open, AppKit refuses by itself and asks no
//! handler, unless that window has
//! `setPreventsApplicationTerminationWhenModal(false)`.
//!
//! ## Handlers
//!
//! The third argument is a struct of optional functions, each taking the
//! context pointer:
//!
//! | Function                           | When                                        |
//! | ---------------------------------- | ------------------------------------------- |
//! | `launched(context) void`           | launching finished: make the first windows  |
//! | `shouldQuit(context) bool`         | asked to quit; false refuses                |
//! | `quitAnswer(context) QuitAnswer`   | the same, in its place: can answer later    |
//! | `willQuit(context) void`           | about to stop, after either agreed          |
//! | `reopened(context, visible) bool`  | the Dock icon was clicked                   |
//!
//! R5 exception: a function MAY have no assertion, because most of them only convert their
//! arguments and call Apple's API. What comes back is outside data, so it MUST be handled as
//! an error or a null, not asserted. A function with a contract of its own MUST assert it.

const std = @import("std");
const cast = @import("../cast.zig");
const objc = @import("../objc/objc.zig");
const foundation = @import("../foundation/foundation.zig");
const dispatch = @import("../dispatch/dispatch.zig");
const cg = @import("../cg/cg.zig");
const generated = @import("generated.zig");

const Application = generated.Application;
const Menu = generated.Menu;
const MenuItem = generated.MenuItem;
const Event = generated.Event;
const String = foundation.String;

pub const Options = struct {
    /// The name in the menu bar's application menu: "About Name", "Quit
    /// Name". Null takes it from the bundle's Info.plist -- see
    /// `addAppBundle` in build.zig -- or, for a bare executable, the
    /// process name.
    name: ?[:0]const u8 = null,
    /// `.regular` has a Dock icon and a menu bar; `.accessory` has neither
    /// but can show windows; `.prohibited` has no UI at all.
    activation_policy: generated.ApplicationActivationPolicy = .regular,
    /// Quit when the last window closes, as a single-window app should.
    quit_after_last_window_closes: bool = true,
    /// Build the standard menu bar. Off for an app that makes its own.
    standard_menu: bool = true,
    /// Bring the app to the front once launched. An app started from a
    /// terminal otherwise opens behind it.
    activate: bool = true,
};

/// What the handler `quitAnswer` says when the app is asked to quit.
pub const QuitAnswer = enum {
    no,
    yes,
    /// Neither yet: `replyToQuit` says which, once the handler has returned. A log out waits for
    /// that. Meanwhile the main queue and the timers in the common modes run on, but other events
    /// wait, so do not make it wait for the user without a window that runs modally.
    later,
};

/// Runs the application until it quits. See the top of this file: it does not return from a log
/// out, a restart or a shutdown.
/// `context` is a pointer handed to every handler; `Handlers` is a struct
/// of the optional functions listed there.
// R8 exception: `context` MAY be `anytype`, because the caller's state can be any type.
// It MUST be a pointer to one item, which `cast.checkPointer` checks.
pub fn run(options: Options, context: anytype, comptime Handlers: type) void {
    const C = @TypeOf(context);
    comptime cast.checkPointer(C);
    if (!dispatch.isMainThread()) @panic("appkit.app.run must be called on the main thread");

    const Erased = struct {
        fn launched(pointer: cast.Context) void {
            if (comptime cast.hasHandler(Handlers, "launched")) {
                Handlers.launched(cast.restore(C, pointer));
            }
        }
        fn quitAnswer(pointer: cast.Context) QuitAnswer {
            if (comptime cast.hasHandler(Handlers, "quitAnswer")) {
                comptime std.debug.assert(!cast.hasHandler(Handlers, "shouldQuit")); // Never asked.
                return Handlers.quitAnswer(cast.restore(C, pointer));
            }
            if (comptime cast.hasHandler(Handlers, "shouldQuit")) {
                return if (Handlers.shouldQuit(cast.restore(C, pointer))) .yes else .no;
            }
            return .yes;
        }
        fn willQuit(pointer: cast.Context) void {
            if (comptime cast.hasHandler(Handlers, "willQuit")) {
                Handlers.willQuit(cast.restore(C, pointer));
            }
        }
        fn reopened(pointer: cast.Context, visible: bool) bool {
            return if (comptime cast.hasHandler(Handlers, "reopened"))
                Handlers.reopened(cast.restore(C, pointer), visible)
            else
                true;
        }
    };

    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();

    const app = Application.sharedApplication();
    // False when the policy cannot change, and then the app runs as it was.
    _ = app.setActivationPolicy(options.activation_policy);
    if (options.standard_menu) app.setMainMenu(standardMenu(appName(options.name)));

    const delegate = Delegate.new();
    defer delegate.release();
    delegate.state().* = .{
        .context = cast.erase(context),
        .launched = Erased.launched,
        .quit_answer = Erased.quitAnswer,
        .will_quit = Erased.willQuit,
        .reopened = Erased.reopened,
        .quit_after_last_window_closes = options.quit_after_last_window_closes,
        .activate = options.activate,
    };
    // The application keeps only a weak reference to its delegate, which is
    // why `delegate` is held here until the loop ends.
    app.setDelegate(delegate.into(generated.ApplicationDelegate));
    defer app.setDelegate(null);

    app.run();
}

/// The name the application goes by: `name`, the bundle's, or the
/// process's. Autoreleased.
fn appName(name: ?[:0]const u8) String {
    // A name that is not UTF-8 is left blank: it is only a menu's title.
    if (name) |given| return (String.init(given) catch String.literal("")).autorelease();
    const bundle = objc.getClass("NSBundle").?.msgSend(objc.Object, "mainBundle", .{});
    const key = String.literal("CFBundleName");
    if (bundle.msgSend(?String, "objectForInfoDictionaryKey:", .{key})) |bundled| {
        return bundled;
    }
    const info = objc.getClass("NSProcessInfo").?.msgSend(objc.Object, "processInfo", .{});
    return info.msgSend(String, "processName", .{});
}

/// Stops the event loop, so that `run` returns -- the quiet way out,
/// which asks nobody. `requestQuit` asks `shouldQuit` first.
pub fn stop() void {
    const app = Application.sharedApplication();
    app.stop(null);
    // The loop only notices once it has an event to finish, and a stop
    // from a timer or a dispatched block may have none; this is one.
    const wake = Event
        .otherEventWithTypeLocationModifierFlagsTimestampWindowNumberContextSubtypeData1Data2(
        .application_defined,
        .zero,
        .{},
        0,
        0,
        null,
        0,
        0,
        0,
    ).?;
    app.postEventAtStart(wake, true);
}

/// Quits the way the Quit menu item does: `shouldQuit` is asked, and if
/// it agrees, `willQuit` runs and `run` returns.
pub fn requestQuit() void {
    Application.sharedApplication().terminate(null);
}

/// The answer to a `quitAnswer` of `later`. A yes runs `willQuit`, and then `run` returns, or the
/// process ends if it was the system that asked. A no goes on as before, and cancels a log out.
/// Without a question that waits, it does nothing: a newer one may have been answered since.
pub fn replyToQuit(is_yes: bool) void {
    std.debug.assert(dispatch.isMainThread());
    const app = Application.sharedApplication();
    const current = app.delegate() orelse return;
    if (!current.object.isKindOf(Delegate.class())) return; // Not from `run`.
    const state = (Delegate{ .object = current.object }).state();
    const waiting = state.waiting;
    state.waiting = .nobody;
    if (waiting == .nobody) return;
    if (is_yes) state.will_quit(state.context);
    switch (waiting) {
        .nobody => {},
        .app => if (is_yes) stop(),
        .system => app.replyToApplicationShouldTerminate(is_yes),
    }
}

/// Runs `f(context)` on the main thread, soon. The way back to AppKit
/// from another thread.
// R8 exception: `context` MAY be `anytype`, because the caller's state can be any type.
// It MUST be a pointer to one item, which `cast.checkPointer` checks.
pub fn onMain(context: anytype, comptime f: fn (@TypeOf(context)) void) void {
    dispatch.Queue.main().async(context, f);
}

/// The Core Graphics context AppKit is drawing into right now -- in a
/// view's `drawRect:`. Borrowed: do not `deinit` it. Null outside of
/// drawing.
pub fn currentContext() ?cg.Context {
    const graphics = generated.GraphicsContext.currentContext() orelse return null;
    return graphics.cgContext();
}

// -- the delegate -----------------------------------------------------------

const quit_reason_keyword: u32 = 0x7768793f; // kAEQuitReason, 'why?'

/// Whether the quit that is being asked for is part of a log out, a restart, a shutdown or a quit
/// of every app. Only those come with a reason. AERegistry.h calls it a parameter of the event,
/// and it has been seen as an attribute too, so look for both.
fn isSystemQuit() bool {
    const manager = objc.getClass("NSAppleEventManager").?.msgSend( // Foundation has it.
        objc.Object,
        "sharedAppleEventManager",
        .{},
    );
    const event = manager.msgSend(?objc.Object, "currentAppleEvent", .{}) orelse return false;
    const attribute = event.msgSend(
        ?objc.Object,
        "attributeDescriptorForKeyword:",
        .{quit_reason_keyword},
    );
    const reason = attribute orelse event.msgSend(
        ?objc.Object,
        "paramDescriptorForKeyword:",
        .{quit_reason_keyword},
    ) orelse return false;
    return reason.msgSend(u32, "enumCodeValue", .{}) != 0;
}

const Delegate = objc.Subclass(.{
    .name = "MacZigApplicationDelegate",
    // As a type, so that each method below is checked against the SDK's.
    .protocols = .{generated.ApplicationDelegate},
}, struct {
    context: cast.Context = null,
    // R9 exception: this MAY be a stored function pointer, because it is the handler of one event,
    // set once and called at one place. It MUST NOT grow into a table that code is dispatched
    // through.
    launched: *const fn (cast.Context) void = noLaunch,
    // R9 exception: this MAY be a stored function pointer, because it is the handler of one event,
    // set once and called at one place. It MUST NOT grow into a table that code is dispatched
    // through.
    quit_answer: *const fn (cast.Context) QuitAnswer = alwaysQuit,
    // R9 exception: this MAY be a stored function pointer, because it is the handler of one event,
    // set once and called at one place. It MUST NOT grow into a table that code is dispatched
    // through.
    will_quit: *const fn (cast.Context) void = noLaunch,
    // R9 exception: this MAY be a stored function pointer, because it is the handler of one event,
    // set once and called at one place. It MUST NOT grow into a table that code is dispatched
    // through.
    reopened: *const fn (cast.Context, bool) bool = alwaysReopen,
    quit_after_last_window_closes: bool = true,
    activate: bool = true,
    /// Who waits for `replyToQuit`.
    waiting: enum { nobody, app, system } = .nobody,

    fn noLaunch(_: cast.Context) void {}
    fn alwaysQuit(_: cast.Context) QuitAnswer {
        return .yes;
    }
    fn alwaysReopen(_: cast.Context, _: bool) bool {
        return true;
    }

    pub fn @"applicationDidFinishLaunching:"(self: *@This(), _: objc.Object) void {
        self.launched(self.context);
        if (self.activate) {
            const app = Application.sharedApplication();
            // -activate is macOS 14; before that, the older spelling.
            if (app.object.respondsTo("activate")) {
                app.activate();
            } else {
                app.activateIgnoringOtherApps(true);
            }
        }
    }

    /// Every route to quitting comes through here. Instead of letting
    /// AppKit call exit(), stop the loop so that `run` returns -- unless
    /// the system asks, which takes `cancel` for a refusal.
    pub fn @"applicationShouldTerminate:"(
        self: *@This(),
        _: objc.Object,
    ) generated.ApplicationTerminateReply {
        const is_system = isSystemQuit();
        self.waiting = .nobody; // This question is in place of one that still waited.
        switch (self.quit_answer(self.context)) {
            .no => return .cancel,
            .yes => {
                self.will_quit(self.context);
                if (is_system) return .now;
                stop();
                return .cancel;
            },
            .later => {
                self.waiting = if (is_system) .system else .app;
                return if (is_system) .later else .cancel;
            },
        }
    }

    pub fn @"applicationShouldTerminateAfterLastWindowClosed:"(
        self: *@This(),
        _: objc.Object,
    ) bool {
        return self.quit_after_last_window_closes;
    }

    pub fn @"applicationShouldHandleReopen:hasVisibleWindows:"(
        self: *@This(),
        _: objc.Object,
        visible: bool,
    ) bool {
        return self.reopened(self.context, visible);
    }
});

// -- the menu bar ---------------------------------------------------------

/// The menus every Mac app has: the application menu (About, Hide, Quit)
/// and a Window menu (Minimize, Zoom, Close). Without them a bare
/// executable does not even quit on Command-Q.
fn standardMenu(name: String) Menu {
    const bar = Menu.alloc().initWithTitle(.literal("")).autorelease();

    const app_menu = Menu.alloc().initWithTitle(.literal("")).autorelease();
    addItem(app_menu, "About ", name, "orderFrontStandardAboutPanel:", "", .{});
    app_menu.addItem(MenuItem.separatorItem());
    addItem(app_menu, "Hide ", name, "hide:", "h", .{ .command = true });
    addItem(
        app_menu,
        "Hide Others",
        .literal(""),
        "hideOtherApplications:",
        "h",
        .{ .command = true, .option = true },
    );
    addItem(app_menu, "Show All", .literal(""), "unhideAllApplications:", "", .{});
    app_menu.addItem(MenuItem.separatorItem());
    addItem(app_menu, "Quit ", name, "terminate:", "q", .{ .command = true });
    submenu(bar, app_menu, "");

    const window_menu = Menu.alloc().initWithTitle(.literal("Window")).autorelease();
    addItem(
        window_menu,
        "Minimize",
        .literal(""),
        "performMiniaturize:",
        "m",
        .{ .command = true },
    );
    addItem(window_menu, "Zoom", .literal(""), "performZoom:", "", .{});
    window_menu.addItem(MenuItem.separatorItem());
    addItem(window_menu, "Close", .literal(""), "performClose:", "w", .{ .command = true });
    submenu(bar, window_menu, "Window");
    Application.sharedApplication().setWindowsMenu(window_menu);

    return bar;
}

fn addItem(
    menu: Menu,
    comptime title: [:0]const u8,
    suffix: String,
    comptime action: [:0]const u8,
    comptime key: [:0]const u8,
    modifiers: generated.EventModifierFlags,
) void {
    const full = String.literal(title).appending(suffix);
    const item = MenuItem.alloc().initWithTitleActionKeyEquivalent(
        full,
        objc.Sel.cached(action),
        .literal(key),
    );
    item.setKeyEquivalentModifierMask(modifiers);
    menu.addItem(item);
    item.release();
}

fn submenu(bar: Menu, menu: Menu, comptime title: [:0]const u8) void {
    const holder = MenuItem.alloc().initWithTitleActionKeyEquivalent(
        .literal(title),
        null,
        .literal(""),
    );
    holder.setSubmenu(menu);
    bar.addItem(holder);
    holder.release();
}
