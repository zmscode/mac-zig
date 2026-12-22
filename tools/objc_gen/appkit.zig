//! What `zig build generate` wraps from AppKit. Add a class, an enum, a
//! struct or a protocol here and regenerate; `src/appkit/generated.zig` is
//! the result.
//!
//! A class listed here gets a wrapper struct, and every other listed class
//! that mentions it gets that type instead of a bare `objc.Object`. An enum
//! listed here gets a Zig `enum` -- or, for an option set, a
//! `packed struct` of flags -- and a method using an enum that is *not*
//! listed is left out, since its size is unknown. The comment at the end
//! of each generated struct names what was left out and why.

pub const framework = "AppKit";
pub const imports = [_][]const u8{"AppKit/AppKit.h"};
pub const prefixes = [_][]const u8{"NS"};
/// The frameworks whose `extern` constants and C functions are generated.
pub const frameworks = [_][]const u8{"AppKit"};

pub const classes = [_][]const u8{
    "NSResponder",
    "NSApplication",
    "NSRunningApplication",
    "NSWindow",
    "NSView",
    "NSScreen",
    "NSColor",
    "NSEvent",
    "NSMenu",
    "NSMenuItem",
    "NSImage",
    "NSCursor",
    "NSGraphicsContext",
    "NSImageRep",
    "NSBitmapImageRep",
    "NSAppearance",
    "NSTrackingArea",
    "NSGlassEffectView",
    "NSGlassEffectContainerView",
    "NSPasteboard",
    "NSTextInputContext",
    "NSControl",
    "NSButton",
    "NSAlert",
    "NSPanel",
    "NSSavePanel",
    "NSOpenPanel",
    "NSPasteboardItem",
    "NSWorkspace",
    "NSWorkspaceOpenConfiguration",
    "NSWorkspaceAuthorization",
    "NSSound",
    "NSHapticFeedbackManager",
    "NSVisualEffectView",
    "NSColorSampler",
    "NSDraggingSession",
    "NSDraggingItem",
    "NSDraggingImageComponent",
    "NSFilePromiseProvider",
    "NSFilePromiseReceiver",
    "NSSpellChecker",
    "NSAccessibilityElement",
    "NSAccessibilityCustomAction",
};

/// Protocols whose methods go to every listed class that adopts them. Listed, not taken whole,
/// because some are of no use here (`NSCoding`) and some are huge (`NSAccessibility`). List only
/// ones whose methods are required: an optional one may not be there to call.
pub const adopted = [_][]const u8{
    "NSAppearanceCustomization",
    "NSUserInterfaceItemIdentification",
    "NSAnimatablePropertyContainer",
};

pub const enums = [_][]const u8{
    "NSWindowStyleMask",
    "NSBackingStoreType",
    "NSWindowOrderingMode",
    "NSWindowCollectionBehavior",
    "NSWindowTitleVisibility",
    "NSWindowButton",
    "NSWindowTabbingMode",
    "NSWindowToolbarStyle",
    "NSWindowAnimationBehavior",
    "NSWindowOcclusionState",
    "NSWindowSharingType",
    "NSTitlebarSeparatorStyle",
    "NSApplicationActivationPolicy",
    "NSApplicationActivationOptions",
    "NSApplicationPresentationOptions",
    "NSApplicationTerminateReply",
    "NSApplicationOcclusionState",
    "NSRequestUserAttentionType",
    "NSEventType",
    "NSEventMask",
    "NSEventModifierFlags",
    "NSEventPhase",
    "NSEventSubtype",
    "NSEventButtonMask",
    "NSPointingDeviceType",
    "NSPressureBehavior",
    "NSAutoresizingMaskOptions",
    "NSFocusRingType",
    "NSUserInterfaceLayoutDirection",
    "NSViewLayerContentsRedrawPolicy",
    "NSViewLayerContentsPlacement",
    "NSImageScaling",
    "NSCompositingOperation",
    "NSMenuPresentationStyle",
    "NSMenuSelectionMode",
    "NSMenuProperties",
    "NSMenuItemImageVisibility",
    "NSRectEdge",
    "NSWindowDepth",
    "NSAlignmentOptions",
    "NSWindowUserTabbingPreference",
    "NSWindowListOptions",
    "NSWindowNumberListOptions",
    "NSSelectionDirection",
    "NSApplicationDelegateReply",
    "NSColorType",
    "NSColorSystemEffect",
    "NSControlTint",
    "NSImageResizingMode",
    "NSImageCacheMode",
    "NSTIFFCompression",
    "NSDisplayGamut",
    "NSEventGestureAxis",
    "NSEventSwipeTrackingOptions",
    "NSTouchPhase",
    "NSHorizontalDirections",
    "NSVerticalDirections",
    "NSCursorFrameResizePosition",
    "NSCursorFrameResizeDirections",
    "NSScreenTouchCapabilities",
    "NSBitmapFormat",
    "NSBitmapImageFileType",
    "NSImageRepLoadStatus",
    "NSImageLayoutDirection",
    "NSColorRenderingIntent",
    "NSImageInterpolation",
    "NSLayoutConstraintOrientation",
    "NSLayoutAttribute",
    "NSWindowBackingLocation",
    "NSTrackingAreaOptions",
    "NSGlassEffectViewStyle",
    "NSPasteboardContentsOptions",
    "NSPasteboardAccessBehavior",
    "NSTextCursorAccessoryPlacement",
    "NSDragOperation",
    "NSDraggingFormation",
    "NSDraggingContext",
    "NSDraggingItemEnumerationOptions",
    "NSPasteboardWritingOptions",
    "NSSpringLoadingHighlight",
    "NSViewExclusiveGestureBehavior",
    "NSTouchTypeMask",
    "NSRemoteNotificationType",
    "NSApplicationPrintReply",
    "NSAlertStyle",
    "NSControlSize",
    "NSControlBorderShape",
    "NSControlEvents",
    "NSButtonType",
    "NSBezelStyle",
    "NSTintProminence",
    "NSCellImagePosition",
    "NSLineBreakMode",
    "NSTextAlignment",
    "NSWritingDirection",
    "NSWorkspaceIconCreationOptions",
    "NSWorkspaceLaunchOptions",
    "NSWorkspaceAuthorizationType",
    "NSHapticFeedbackPattern",
    "NSHapticFeedbackPerformanceTime",
    "NSVisualEffectMaterial",
    "NSVisualEffectBlendingMode",
    "NSVisualEffectState",
    "NSBackgroundStyle",
    "NSCorrectionResponse",
    "NSCorrectionIndicatorType",
    "NSAccessibilityOrientation",
    "NSAccessibilitySortDirection",
    "NSAccessibilityRulerMarkerType",
    "NSAccessibilityUnits",
    "NSAccessibilityPriorityLevel",
    // Foundation's, which AppKit's methods take.
    "NSComparisonResult",
};

/// C structs that methods take or return, emitted as `extern struct`s.
pub const structs = [_][]const u8{
    "NSEdgeInsets",
};

/// Delegate protocols, emitted with their method signatures so that an
/// `objc.Subclass` adopting one has its methods checked against them.
pub const protocols = [_][]const u8{
    "NSApplicationDelegate",
    "NSWindowDelegate",
    "NSMenuDelegate",
    "NSTextInputClient",
    "NSDraggingInfo",
    "NSDraggingDestination",
    "NSDraggingSource",
    "NSPasteboardWriting",
    "NSFilePromiseProviderDelegate",
    "NSAlertDelegate",
    "NSOpenSavePanelDelegate",
    "NSMenuItemValidation",
    "NSPasteboardItemDataProvider",
    "NSHapticFeedbackPerformer",
    "NSSoundDelegate",
    "NSAccessibility",
};

/// Typedefs of integers whose values are `static` constants, not an enum, such as
/// `NSModalResponse`. Each is generated as an enum of those constants.
pub const integers = [_][]const u8{
    "NSModalResponse",
    "NSControlStateValue",
};

/// Typedefs of `NSString *` whose values are constants, such as `NSAccessibilityRole`: the typedef,
/// and what each constant's name has before and after its own part. Each is generated as a type of
/// its own, with a function for each constant.
pub const strings = [_][3][]const u8{
    .{ "NSAccessibilityRole", "NSAccessibility", "Role" },
    .{ "NSAccessibilitySubrole", "NSAccessibility", "Subrole" },
    .{ "NSAccessibilityNotificationName", "NSAccessibility", "Notification" },
    .{ "NSAccessibilityAttributeName", "NSAccessibility", "Attribute" },
    .{ "NSAccessibilityParameterizedAttributeName", "NSAccessibility", "ParameterizedAttribute" },
};

/// Classes and enums that another manifest generates, and how to spell their wrappers in this
/// one's file.
pub const external = [_][2][]const u8{
    .{ "UTType", "uniform_types.Type" },
    .{ "NSNotificationCenter", "foundation.all.NotificationCenter" },
    .{ "NSOperationQueue", "foundation.all.OperationQueue" },
    .{ "NSTextCheckingResult", "foundation.all.TextCheckingResult" },
    .{ "NSOrthography", "foundation.all.Orthography" },
    // An integer in the SDK, whose bits are the constants of this one.
    .{ "NSTextCheckingTypes", "foundation.all.TextCheckingType" },
};

/// Categories of listed classes whose own names no prefix covers, which clang has to be asked for.
pub const categories = [_][]const u8{};
