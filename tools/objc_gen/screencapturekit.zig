//! What `zig build generate` wraps from ScreenCaptureKit. The result is
//! `src/screencapturekit/generated.zig`.
//!
//! Capturing the screen, a window or an app: `SCShareableContent` lists
//! what there is, an `SCContentFilter` picks from it, an
//! `SCStreamConfiguration` says how, and an `SCStream` delivers frames --
//! `CMSampleBuffer`s holding IOSurface-backed `CVPixelBuffer`s -- to an
//! `SCStreamOutput`. `SCScreenshotManager` takes a single frame.

pub const framework = "ScreenCaptureKit";
pub const imports = [_][]const u8{"ScreenCaptureKit/ScreenCaptureKit.h"};
pub const prefixes = [_][]const u8{"SC"};
/// The frameworks whose `extern` constants and C functions are generated.
pub const frameworks = [_][]const u8{"ScreenCaptureKit"};

pub const classes = [_][]const u8{
    // What there is to capture.
    "SCShareableContent",
    "SCShareableContentInfo",
    "SCDisplay",
    "SCWindow",
    "SCRunningApplication",
    // What to capture, and how.
    "SCContentFilter",
    "SCStreamConfiguration",
    // Capturing.
    "SCStream",
    "SCScreenshotManager",
    "SCScreenshotConfiguration",
    "SCScreenshotOutput",
    "SCRecordingOutput",
    "SCRecordingOutputConfiguration",
    // The system's own picker.
    "SCContentSharingPicker",
    "SCContentSharingPickerConfiguration",
};

pub const protocols = [_][]const u8{
    "SCStreamOutput",
    "SCStreamDelegate",
    "SCRecordingOutputDelegate",
    "SCContentSharingPickerObserver",
};

/// Protocols whose methods go to every listed class that adopts them. Listed, not taken whole,
/// because some are of no use here (`NSCoding`) and some are huge (`NSAccessibility`). List only
/// ones whose methods are required: an optional one may not be there to call.
pub const adopted = [_][]const u8{};

pub const enums = [_][]const u8{
    "SCStreamOutputType",
    "SCFrameStatus",
    "SCPresenterOverlayAlertSetting",
    "SCStreamType",
    "SCCaptureResolutionType",
    "SCCaptureDynamicRange",
    "SCStreamConfigurationPreset",
    "SCShareableContentStyle",
    "SCContentSharingPickerMode",
    "SCScreenshotDisplayIntent",
    "SCScreenshotDynamicRange",
    "SCStreamErrorCode",
};

pub const structs = [_][]const u8{};

/// Typedefs of integers whose values are `static` constants, not an enum, such as
/// `NSModalResponse`. Each is generated as an enum of those constants.
pub const integers = [_][]const u8{};

/// Typedefs of `NSString *` whose values are constants, such as `NSAccessibilityRole`: the typedef,
/// and what each constant's name has before and after its own part. Each is generated as a type of
/// its own, with a function for each constant.
pub const strings = [_][3][]const u8{};

/// Classes that another manifest generates, and how to spell their wrappers in this one's file.
pub const external = [_][2][]const u8{};

/// Categories of listed classes whose own names no prefix covers, which clang has to be asked for.
pub const categories = [_][]const u8{};
