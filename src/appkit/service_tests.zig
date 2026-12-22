//! The system's services: the workspace, sounds, haptics, blurred backgrounds, the colour sampler.
//!
//! Nothing is opened, shown, played or felt. What would do so is only compiled, in `useServices`.

const std = @import("std");
const objc = @import("../objc/objc.zig");
const foundation = @import("../foundation/foundation.zig");
const appkit = @import("appkit.zig");
// Not the namespace, which the build can leave out.
const types = @import("../uniformtypeidentifiers/generated.zig");

test "the workspace knows which application opens what, without opening it" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    const workspace = appkit.Workspace.sharedWorkspace();
    const finder = workspace.urlForApplicationWithBundleIdentifier(.literal("com.apple.finder")).?;
    const finder_path = finder.path().?; // A file's URL has one.
    try std.testing.expect(finder_path.eql(.literal("/System/Library/CoreServices/Finder.app")));
    try std.testing.expect(workspace.isFilePackageAtPath(finder_path));
    try std.testing.expect(!workspace.isFilePackageAtPath(.literal("/System/Library")));
    try std.testing.expectEqual(null, workspace.urlForApplicationWithBundleIdentifier(
        .literal("com.example.mac-zig.no-such-application"),
    ));

    const page = try foundation.Url.init("https://example.com");
    defer page.deinit();
    const browser = workspace.urlForApplicationToOpenURL(page).?; // macOS comes with one.
    try std.testing.expect(workspace.isFilePackageAtPath(browser.path().?));
    const unknown = try foundation.Url.init("mac-zig-no-such-scheme://example");
    defer unknown.deinit();
    try std.testing.expectEqual(null, workspace.urlForApplicationToOpenURL(unknown));
}

test "the workspace has an icon for a file and for a type" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    const workspace = appkit.Workspace.sharedWorkspace();
    const icons = [_]appkit.Image{
        workspace.iconForFile(.literal("/System/Library/CoreServices/Finder.app")),
        workspace.iconForContentType(types.Type.typeWithFilenameExtension(.literal("txt")).?),
        workspace.iconForContentType(types.Type.typeWithIdentifier(.literal("public.folder")).?),
    };
    for (icons) |icon| {
        try std.testing.expect(icon.isValid());
        // The size that Apple documents for an icon.
        try std.testing.expectEqual(32, icon.size().width);
        try std.testing.expectEqual(32, icon.size().height);
    }
    const folder = icons[2].tiffRepresentation().?; // It is valid.
    const text = icons[1].tiffRepresentation().?;
    try std.testing.expect(!std.mem.eql(u8, folder.bytes(), text.bytes()));
}

test "the display settings agree with the ones that the user chose" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    const workspace = appkit.Workspace.sharedWorkspace();
    // System Settings keeps them here, and leaves out one that was never changed.
    const settings = foundation.all.UserDefaults.alloc().initWithSuiteName(
        .literal("com.apple.universalaccess"),
    ).?;
    defer settings.release();
    const contrast = workspace.accessibilityDisplayShouldIncreaseContrast();
    try std.testing.expectEqual(settings.boolForKey(.literal("increaseContrast")), contrast);
    try std.testing.expectEqual(
        settings.boolForKey(.literal("reduceMotion")),
        workspace.accessibilityDisplayShouldReduceMotion(),
    );
    // More contrast takes the transparency away as well.
    try std.testing.expectEqual(
        settings.boolForKey(.literal("reduceTransparency")) or contrast,
        workspace.accessibilityDisplayShouldReduceTransparency(),
    );
}

test "a change of the display settings is observed on the workspace's own centre" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    const workspace = appkit.Workspace.sharedWorkspace();
    const name = appkit.all.workspaceAccessibilityDisplayOptionsDidChangeNotification();
    const Observer = objc.Block(struct { heard: *usize }, fn (foundation.all.Notification) void);
    var heard: usize = 0;
    var observer = Observer.init(.{ .heard = &heard }, struct {
        fn changed(captures: *const Observer.Captures, _: foundation.all.Notification) void {
            captures.heard.* += 1;
        }
    }.changed);
    const centre = workspace.notificationCenter();
    const token = centre.addObserverForNameObjectQueueUsingBlock(name, null, null, observer.ref());
    // Only this process hears it: a centre does not reach other programs.
    centre.postNotificationNameObject(name, workspace.object);
    try std.testing.expectEqual(1, heard);
    foundation.all.NotificationCenter.defaultCenter().postNotificationNameObject(name, null);
    try std.testing.expectEqual(1, heard);
    centre.removeObserver(token);
    centre.postNotificationNameObject(name, workspace.object);
    try std.testing.expectEqual(1, heard);
}

const sample_rate = 8000;
const sample_count = sample_rate / 20;

/// A twentieth of a second of silence as a WAV file: 8-bit, one channel.
fn createSilence() [44 + sample_count]u8 {
    var wave: [44 + sample_count]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&wave);
    writeSilence(&writer) catch unreachable; // The array is as long as what is written.
    std.debug.assert(writer.end == wave.len);
    return wave;
}

fn writeSilence(writer: *std.Io.Writer) std.Io.Writer.Error!void {
    try writer.writeAll("RIFF");
    try writer.writeInt(u32, 36 + sample_count, .little);
    try writer.writeAll("WAVEfmt ");
    try writer.writeInt(u32, 16, .little); // The length of this part.
    try writer.writeInt(u16, 1, .little); // Samples as they are, not compressed.
    try writer.writeInt(u16, 1, .little); // Channels.
    try writer.writeInt(u32, sample_rate, .little);
    try writer.writeInt(u32, sample_rate, .little); // Bytes a second.
    try writer.writeInt(u16, 1, .little); // Bytes for a sample of every channel.
    try writer.writeInt(u16, 8, .little); // Bits a sample.
    try writer.writeAll("data");
    try writer.writeInt(u32, sample_count, .little);
    try writer.splatByteAll(0x80, sample_count); // The middle, for samples without a sign.
}

const Listener = objc.Subclass(.{
    .name = "MacZigTestSoundDelegate",
    .protocols = .{ appkit.SoundDelegate, appkit.HapticFeedbackPerformer },
}, struct {
    finished: ?bool = null,
    pattern: ?appkit.HapticFeedbackPattern = null,

    pub fn @"sound:didFinishPlaying:"(self: *@This(), _: appkit.Sound, whole: bool) void {
        self.finished = whole;
    }

    pub fn @"performFeedbackPattern:performanceTime:"(
        self: *@This(),
        pattern: appkit.HapticFeedbackPattern,
        time: appkit.all.HapticFeedbackPerformanceTime,
    ) void {
        std.debug.assert(time == .now);
        self.pattern = pattern;
    }
});

test "a sound is as long as its samples, and is not played" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    const wave = createSilence();
    const data = foundation.Data.init(&wave);
    defer data.deinit();
    const sound = appkit.Sound.alloc().initWithData(data).?; // The file is whole.
    defer sound.release();
    try std.testing.expectApproxEqAbs(0.05, sound.duration(), 0.001);
    try std.testing.expect(!sound.isPlaying());
    sound.setVolume(0.25);
    try std.testing.expectEqual(0.25, sound.volume());
    sound.setLoops(true);
    try std.testing.expect(sound.loops());

    const listener = Listener.new();
    defer listener.release();
    sound.setDelegate(listener.into(appkit.SoundDelegate));
    defer sound.setDelegate(null);
    sound.delegate().?.soundDidFinishPlaying(sound, true);
    try std.testing.expectEqual(true, listener.state().finished);

    // One of the system's, by name.
    try std.testing.expect(appkit.Sound.soundNamed(.literal("Ping")).?.duration() > 0);
    try std.testing.expectEqual(null, appkit.Sound.soundNamed(.literal("mac-zig-no-such-sound")));
}

test "haptic feedback has a performer, and a Zig one can stand in for it" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    const performer = appkit.HapticFeedbackManager.defaultPerformer();
    try std.testing.expect(performer.object.respondsTo("performFeedbackPattern:performanceTime:"));

    const stand_in = Listener.new();
    defer stand_in.release();
    stand_in.into(appkit.HapticFeedbackPerformer).performFeedbackPatternPerformanceTime(
        .level_change,
        .now,
    );
    try std.testing.expectEqual(
        appkit.HapticFeedbackPattern.level_change,
        stand_in.state().pattern,
    );
}

test "a visual effect view keeps its material, and its material decides the style on top" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    _ = appkit.Application.sharedApplication();
    const view = appkit.VisualEffectView.new();
    defer view.release();
    try std.testing.expectEqual(appkit.VisualEffectMaterial.appearance_based, view.material());
    view.setMaterial(.sidebar);
    try std.testing.expectEqual(appkit.VisualEffectMaterial.sidebar, view.material());
    view.setBlendingMode(.within_window);
    try std.testing.expectEqual(.within_window, view.blendingMode());
    view.setState(.active);
    try std.testing.expectEqual(.active, view.state());
    try std.testing.expectEqual(.normal, view.interiorBackgroundStyle());
    view.setMaterial(.selection);
    view.setEmphasized(true);
    try std.testing.expectEqual(.emphasized, view.interiorBackgroundStyle());
    try std.testing.expect(!view.into(appkit.View).isOpaque());
}

test "opening keeps its options" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    const options = appkit.WorkspaceOpenConfiguration.configuration();
    try std.testing.expect(options.activates()); // As Apple documents.
    options.setActivates(false);
    try std.testing.expect(!options.activates());
    options.setAddsToRecentItems(false);
    try std.testing.expect(!options.addsToRecentItems());
}

/// Never called, since each would open, play or show something: that it compiles shows that the
/// handlers have their types.
fn useServices(
    page: foundation.Url,
    opened: objc.BlockRef(fn (?appkit.RunningApplication, ?foundation.ErrorObject) void),
    picked: objc.BlockRef(fn (?appkit.Color) void),
) void {
    const workspace = appkit.Workspace.sharedWorkspace();
    std.debug.assert(workspace.openURL(page));
    const options = appkit.WorkspaceOpenConfiguration.configuration();
    workspace.openURLConfigurationCompletionHandler(page, options, opened);
    workspace.activateFileViewerSelectingURLs(.init(&.{page}));
    const sound = appkit.Sound.soundNamed(.literal("Ping")).?; // The system has it.
    std.debug.assert(sound.play());
    appkit.HapticFeedbackManager.defaultPerformer().performFeedbackPatternPerformanceTime(
        .alignment,
        .draw_completed,
    );
    appkit.ColorSampler.new().showSamplerWithSelectionHandler(picked);
}

test "the calls that open, play or show something compile" {
    std.mem.doNotOptimizeAway(&useServices);
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    const sampler = appkit.ColorSampler.new();
    defer sampler.release();
    try std.testing.expect(sampler.object.respondsTo("showSamplerWithSelectionHandler:"));
}
