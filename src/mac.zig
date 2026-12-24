//! Zig bindings for the macOS system frameworks.
//!
//! One package, one translated C layer, one `Error` set, and a namespace
//! per framework:
//!
//! ```zig
//! const mac = @import("mac");
//!
//! const ctx = try mac.cg.Context.initBitmap(.{ .width = 400, .height = 300 });
//! defer ctx.deinit();
//! ```
//!
//! A program that only wants one framework can pull the namespace out and
//! forget the umbrella is there:
//!
//! ```zig
//! const cg = @import("mac").cg;
//! ```
//!
//! ## Why one package
//!
//! These frameworks share CoreFoundation's types. A `CFStringRef` produced
//! by CoreGraphics has to be the *same Zig type* as one consumed by IOKit,
//! or the two cannot be passed between. Separate packages, each running
//! `translate-c` over its own headers, would each emit their own
//! incompatible `CFStringRef`. So there is one translation unit here,
//! covering every framework that is switched on, and one `cf` namespace
//! that all of them share.
//!
//! ## What is here
//!
//! - `cg` -- CoreGraphics: 2D drawing, images, PDF, displays, the window
//!   list and synthetic input. Optionally ImageIO and a CoreText bridge.
//! - `iokit` -- power sources: battery charge and time remaining.
//! - `objc` -- the Objective-C runtime: messages, classes defined from
//!   Zig, blocks. The bridge to Foundation, AppKit, Metal and the rest.
//! - `foundation` -- Foundation's everyday classes as Zig types.
//! - `appkit` -- AppKit, from wrappers generated out of the SDK.
//! - `metal` -- Metal, generated, and QuartzCore's Metal layer.
//! - `iosurface` -- pixel buffers shared across processes and the GPU.
//! - `corevideo` -- video pixel buffers, their Metal textures, and the
//!   display link; `coremedia` -- the sample buffers frames arrive in.
//! - `screencapturekit` -- capturing the screen, a window or an app.
//! - `dispatch` -- Grand Central Dispatch: queues and the main thread.
//! - `cf` -- just enough CoreFoundation to work the rest, and to wake the
//!   main run loop when a file descriptor can be read.

// R8 exception: the feature flags MAY choose what is compiled, because a dependent links only
// the frameworks it asks for. Each flag MUST also be listed in README's "Build options".
const build_options = @import("mac_build_options");

/// The complete, mechanically translated C API of every framework that is
/// switched on, for the corners the wrappers do not cover.
pub const raw = @import("mac_raw");

/// The `Error` set, shared by every framework in the package.
pub const errors = @import("errors.zig");

/// Just enough CoreFoundation to work the frameworks above it: strings,
/// data, numbers, arrays, dictionaries and URLs. Also file descriptors that
/// wake the main run loop.
pub const cf = @import("cf.zig");

/// CoreGraphics: contexts, paths, colours, images, gradients, PDF,
/// displays, the window list and synthetic input.
pub const cg = @import("cg/cg.zig");

/// IOKit's power sources: battery charge, mains or battery, time
/// remaining. Under `-Diokit` (on by default); without it this namespace
/// holds only `enabled = false`.
pub const iokit = if (build_options.iokit) @import("iokit/iokit.zig") else struct {
    pub const enabled = false;
};

/// The Objective-C runtime: sending messages, defining classes and
/// making blocks from Zig. Under `-Dobjc` (on by default), which also
/// links Foundation; without it this namespace holds only
/// `enabled = false`.
pub const objc = if (build_options.objc) @import("objc/objc.zig") else struct {
    pub const enabled = false;
};

/// Foundation's everyday classes -- strings, numbers, data, URLs, arrays,
/// dictionaries, errors -- as Zig types. Under `-Dobjc`.
pub const foundation = if (build_options.objc) @import("foundation/foundation.zig") else struct {
    pub const enabled = false;
};

/// AppKit, from wrappers generated out of the SDK: windows, views, the
/// application, events, menus. Under `-Dappkit` (on by default with
/// `-Dobjc`).
pub const appkit = if (build_options.appkit) @import("appkit/appkit.zig") else struct {
    pub const enabled = false;
};

/// IOSurface: pixel buffers shared between processes, and between the
/// CPU and the GPU. Under `-Diosurface` (on by default).
pub const iosurface = if (build_options.iosurface) @import("iosurface/iosurface.zig") else struct {
    pub const enabled = false;
};

/// CoreVideo: pixel buffers, Metal textures over them without a copy,
/// and the display link. Under `-Dcorevideo` (on by default).
pub const corevideo = if (build_options.corevideo) @import("corevideo/corevideo.zig") else struct {
    pub const enabled = false;
};

/// The corner of CoreMedia that video frames arrive in: sample buffers
/// and their timing. Under `-Dcorevideo`.
pub const coremedia = if (build_options.corevideo) @import("coremedia/coremedia.zig") else struct {
    pub const enabled = false;
};

/// Metal, from wrappers generated out of the SDK, and the part of
/// QuartzCore that shows it on screen. Under `-Dmetal` (on by default with
/// `-Dobjc`).
pub const metal = if (build_options.metal) @import("metal/metal.zig") else struct {
    pub const enabled = false;
};

/// ScreenCaptureKit, from wrappers generated out of the SDK: capturing
/// displays, windows and apps as a stream of frames. Under
/// `-Dscreencapturekit` (on by default with `-Dobjc` and `-Dcorevideo`).
pub const screencapturekit = if (build_options.screencapturekit)
    @import("screencapturekit/screencapturekit.zig")
else
    struct {
        pub const enabled = false;
    };

/// UniformTypeIdentifiers, from wrappers generated out of the SDK: what
/// kind of thing a file or some data is. Under `-Duniformtypeidentifiers`
/// (on by default with `-Dobjc`).
pub const uniformtypeidentifiers = if (build_options.uniformtypeidentifiers)
    @import("uniformtypeidentifiers/uniformtypeidentifiers.zig")
else
    struct {
        pub const enabled = false;
    };

/// Quick Look's panel, from wrappers generated out of the SDK: a file shown
/// without opening it. Under `-Dquicklookui` (on by default with
/// `-Dappkit`).
pub const quicklookui = if (build_options.quicklookui)
    @import("quicklookui/quicklookui.zig")
else
    struct {
        pub const enabled = false;
    };

/// FSEvents: what changed in a directory and in everything in it, told on a
/// dispatch queue. Under `-Dfsevents` (on by default).
pub const fsevents = if (build_options.fsevents)
    @import("fsevents/fsevents.zig")
else
    struct {
        pub const enabled = false;
    };

/// Keyboard layouts: which character a key types, and whether it is a dead
/// key. Under `-Dkeyboard` (on by default).
pub const keyboard = if (build_options.keyboard)
    @import("keyboard/keyboard.zig")
else
    struct {
        pub const enabled = false;
    };

/// Grand Central Dispatch: queues, semaphores, and the main thread.
/// Part of libSystem, so always here.
pub const dispatch = @import("dispatch/dispatch.zig");

pub const Error = errors.Error;

/// Which optional pieces this build has. Check these rather than assuming,
/// since a dependent can switch them off.
pub const features: Features = .{
    .imageio = build_options.imageio,
    .coretext = build_options.coretext,
    .iokit = build_options.iokit,
    .iosurface = build_options.iosurface,
    .corevideo = build_options.corevideo,
    .objc = build_options.objc,
    .appkit = build_options.appkit,
    .metal = build_options.metal,
    .screencapturekit = build_options.screencapturekit,
    .uniformtypeidentifiers = build_options.uniformtypeidentifiers,
    .quicklookui = build_options.quicklookui,
    .fsevents = build_options.fsevents,
    .keyboard = build_options.keyboard,
};

pub const Features = struct {
    /// `mac.cg.imageio`: reading and writing image files.
    imageio: bool,
    /// `mac.cg.text`: drawing a string.
    coretext: bool,
    /// `mac.iokit`: power sources.
    iokit: bool,
    /// `mac.iosurface`: shared pixel buffers.
    iosurface: bool,
    /// `mac.corevideo` and `mac.coremedia`: video frames.
    corevideo: bool,
    /// `mac.objc` and `mac.foundation`: the Objective-C runtime, and
    /// Foundation.
    objc: bool,
    /// `mac.appkit`: AppKit.
    appkit: bool,
    /// `mac.metal`: Metal and QuartzCore.
    metal: bool,
    /// `mac.screencapturekit`: screen capture.
    screencapturekit: bool,
    /// `mac.uniformtypeidentifiers`: kinds of files and data.
    uniformtypeidentifiers: bool,
    /// `mac.quicklookui`: Quick Look's preview panel.
    quicklookui: bool,
    /// `mac.fsevents`: changes to files.
    fsevents: bool,
    /// `mac.keyboard`: keyboard layouts.
    keyboard: bool,
};

test {
    // Listed rather than `refAllDecls`, which would also walk `raw` and
    // force the Mach message headers' size assertions -- those cover
    // bitfield structs that translate-c can only render as `opaque`.
    _ = errors;
    _ = cf;
    _ = @import("cast.zig");
    _ = @import("compile_test.zig");
    _ = cg;
    _ = iokit;
    _ = objc;
    _ = foundation;
    _ = appkit;
    _ = dispatch;
    _ = metal;
    _ = iosurface;
    _ = corevideo;
    _ = coremedia;
    _ = screencapturekit;
    _ = uniformtypeidentifiers;
    _ = quicklookui;
    _ = fsevents;
    _ = keyboard;
}
