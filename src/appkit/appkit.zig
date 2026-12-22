//! [AppKit](https://developer.apple.com/documentation/appkit), from
//! wrappers generated out of the SDK's headers -- reached as `mac.appkit`,
//! under `-Dappkit`.
//!
//! Each class is a struct over one `objc.Object`, with a method per
//! Objective-C method and the types mapped for you:
//!
//! ```zig
//! const appkit = mac.appkit;
//!
//! const app = appkit.Application.sharedApplication();
//! _ = app.setActivationPolicy(.regular);
//!
//! const window = appkit.Window.alloc().initWithContentRectStyleMaskBackingDefer(
//!     .init(0, 0, 480, 320),
//!     .{ .titled = true, .closable = true, .resizable = true },
//!     .buffered,
//!     false,
//! );
//! window.setTitle(.literal("mac-zig"));
//! window.makeKeyAndOrderFront(null);
//! ```
//!
//! ## How the names come out
//!
//! - A class loses its `NS`: `NSWindow` is `Window`.
//! - A method is its selector with the colons taken out and each piece
//!   after the first capitalised: `initWithContentRect:styleMask:backing:defer:`
//!   is `initWithContentRectStyleMaskBackingDefer`. Long, but never
//!   ambiguous, and searchable from Apple's documentation.
//! - An enum loses its `NS` and its constants lose the enum's name and go
//!   to snake case: `NSBackingStoreBuffered` is `BackingStoreType.buffered`.
//!   An option set is a `packed struct` of flags:
//!   `.{ .titled = true, .closable = true }`.
//! - A parameter that would shadow a method keeps its name with a trailing
//!   underscore: `setTitle(title_: foundation.String)`.
//!
//! ## How the types come out
//!
//! `NSString *` is `foundation.String`, `NSArray<NSWindow *> *` is
//! `foundation.Array(Window)`, `NSRect` is `cg.Rect`, `BOOL` is `bool`, a
//! `_Nullable` object is an optional. A class not generated here is
//! `objc.Object`, and a block parameter is an `objc.BlockRef` of the SDK's
//! signature -- pass `block.ref()` of an `objc.Block` with that signature.
//!
//! Constants and C functions are under `all`, in lower camel case:
//! `appkit.all.windowWillCloseNotification()`, `appkit.all.beep()`.
//!
//! Inherited methods live on the superclass's wrapper: `into` converts,
//! and refuses at compile time to convert to something that is not an
//! ancestor. `window.into(appkit.Responder)`.
//!
//! ## Newer classes
//!
//! A class is looked up by name when it is first used, so a program that
//! mentions one the running macOS lacks still links and starts. Ask
//! `classExists`, which every class has, before making one:
//! `if (appkit.GlassEffectView.classExists()) { ... }`. Without asking, it
//! panics.
//!
//! ## Threads
//!
//! AppKit is main-thread only. Nothing here checks.
//!
//! ## Regenerating
//!
//! `zig build generate` rewrites `generated.zig` from
//! `tools/objc_gen/appkit.zig`, the list of classes and enums to wrap.

const generated = @import("generated.zig");

/// Running an application: the event loop, the menu bar, a delegate
/// written in Zig, and getting back to the main thread.
pub const app = @import("app.zig");

/// Mouse and keyboard events made by hand, for a test to send to a window:
/// `appkit.event.mouse(.{ .type = .left_mouse_down, .location = at })`.
pub const event = @import("event.zig");

/// A view that shows Metal, redrawn at the display's refresh rate by a Zig
/// `draw` function. Needs `-Dmetal`.
// R8 exception: the feature flags MAY choose what is compiled, because a dependent links only
// the frameworks it asks for. Each flag MUST also be listed in README's "Build options".
pub const MetalView = if (@import("mac_build_options").metal)
    @import("metal_view.zig").MetalView
else
    struct {
        pub const enabled = false;
    };

/// True when the package was built with `-Dappkit` (the default).
pub const enabled = true;

pub const Responder = generated.Responder;
pub const Application = generated.Application;
pub const RunningApplication = generated.RunningApplication;
pub const Window = generated.Window;
pub const View = generated.View;
pub const Screen = generated.Screen;
pub const Color = generated.Color;
pub const Event = generated.Event;
pub const Menu = generated.Menu;
pub const MenuItem = generated.MenuItem;
pub const Image = generated.Image;
pub const Cursor = generated.Cursor;
pub const GraphicsContext = generated.GraphicsContext;
pub const ImageRep = generated.ImageRep;
pub const BitmapImageRep = generated.BitmapImageRep;
pub const Appearance = generated.Appearance;
pub const TrackingArea = generated.TrackingArea;
// macOS 26 and later: ask `GlassEffectView.classExists()` before using either.
pub const GlassEffectView = generated.GlassEffectView;
pub const GlassEffectContainerView = generated.GlassEffectContainerView;
pub const Pasteboard = generated.Pasteboard;
pub const TextInputContext = generated.TextInputContext;
pub const Control = generated.Control;
pub const Button = generated.Button;
pub const Alert = generated.Alert;
pub const Panel = generated.Panel;
pub const SavePanel = generated.SavePanel;
pub const OpenPanel = generated.OpenPanel;
pub const PasteboardItem = generated.PasteboardItem;
pub const Workspace = generated.Workspace;
pub const WorkspaceOpenConfiguration = generated.WorkspaceOpenConfiguration;
pub const Sound = generated.Sound;
pub const HapticFeedbackManager = generated.HapticFeedbackManager;
pub const VisualEffectView = generated.VisualEffectView;
pub const ColorSampler = generated.ColorSampler;
pub const DraggingSession = generated.DraggingSession;
pub const DraggingItem = generated.DraggingItem;
pub const FilePromiseProvider = generated.FilePromiseProvider;
pub const FilePromiseReceiver = generated.FilePromiseReceiver;
pub const SpellChecker = generated.SpellChecker;
/// Something that a view draws, for assistive programs. The rest of what it can say of itself is
/// `Accessibility.from(element.object)`.
pub const AccessibilityElement = generated.AccessibilityElement;
pub const AccessibilityCustomAction = generated.AccessibilityCustomAction;

pub const EdgeInsets = generated.EdgeInsets;

// Delegate protocols, for an `objc.Subclass`'s `.protocols`: adopted, and
// each method checked against the SDK's signature.
pub const ApplicationDelegate = generated.ApplicationDelegate;
pub const WindowDelegate = generated.WindowDelegate;
pub const MenuDelegate = generated.MenuDelegate;
pub const TextInputClient = generated.TextInputClient;
pub const DraggingInfo = generated.DraggingInfo;
pub const DraggingDestination = generated.DraggingDestination;
pub const DraggingSource = generated.DraggingSource;
pub const PasteboardWriting = generated.PasteboardWriting;
pub const FilePromiseProviderDelegate = generated.FilePromiseProviderDelegate;
pub const AlertDelegate = generated.AlertDelegate;
pub const OpenSavePanelDelegate = generated.OpenSavePanelDelegate;
pub const MenuItemValidation = generated.MenuItemValidation;
pub const PasteboardItemDataProvider = generated.PasteboardItemDataProvider;
pub const HapticFeedbackPerformer = generated.HapticFeedbackPerformer;
pub const SoundDelegate = generated.SoundDelegate;
/// Everything that an element can be asked by an assistive program. Views, windows and
/// `AccessibilityElement`s have all of it: `Accessibility.from(view.object)`.
pub const Accessibility = generated.Accessibility;
pub const AccessibilityObject = @import("accessibility.zig").AccessibilityObject;

/// Everything generated: every class, protocol, enum and struct by its name
/// without `NS`, and every constant and C function in lower camel case --
/// `appkit.all.windowWillCloseNotification()`, `appkit.all.beep()`.
pub const all = generated;

/// Every generated enum and option set, by its name without `NS`.
pub const enums = generated;

pub const WindowStyleMask = generated.WindowStyleMask;
pub const BackingStoreType = generated.BackingStoreType;
pub const ApplicationActivationPolicy = generated.ApplicationActivationPolicy;
pub const EventType = generated.EventType;
pub const EventMask = generated.EventMask;
pub const EventModifierFlags = generated.EventModifierFlags;
pub const TrackingAreaOptions = generated.TrackingAreaOptions;
pub const GlassEffectViewStyle = generated.GlassEffectViewStyle;
pub const AlertStyle = generated.AlertStyle;
/// How a prompt ended. A panel answers `.ok` or `.cancel`; an alert the
/// button by its place, `.alert_first_button_return` and so on, where a
/// fourth button is one more than the third.
pub const ModalResponse = generated.ModalResponse;
pub const ControlStateValue = generated.ControlStateValue;
pub const HapticFeedbackPattern = generated.HapticFeedbackPattern;
pub const VisualEffectMaterial = generated.VisualEffectMaterial;
pub const AccessibilityOrientation = generated.AccessibilityOrientation;

// Strings that the SDK has constants for: `.button()`, or `.from(text)` for one that it lacks.
pub const AccessibilityRole = generated.AccessibilityRole;
pub const AccessibilitySubrole = generated.AccessibilitySubrole;
pub const AccessibilityNotificationName = generated.AccessibilityNotificationName;
pub const AccessibilityAttributeName = generated.AccessibilityAttributeName;
pub const AccessibilityParameterizedAttributeName =
    generated.AccessibilityParameterizedAttributeName;

test {
    _ = @import("tests.zig");
    _ = @import("prompt_tests.zig");
    _ = @import("service_tests.zig");
    _ = @import("dragging_tests.zig");
    _ = @import("spelling_tests.zig");
    _ = @import("accessibility_tests.zig");
    _ = app;
    _ = event;
}
