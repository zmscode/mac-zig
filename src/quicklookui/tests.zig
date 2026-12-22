//! Quick Look's panel. It is made, and never shown.

const std = @import("std");
const objc = @import("../objc/objc.zig");
const foundation = @import("../foundation/foundation.zig");
const cg = @import("../cg/cg.zig");
const appkit = @import("../appkit/appkit.zig");
const quicklook = @import("quicklookui.zig");

const Item = objc.Subclass(.{
    .name = "MacZigTestPreviewItem",
    .protocols = .{quicklook.PreviewItem},
}, struct {
    pub fn previewItemURL(_: *@This()) ?foundation.Url {
        const finder = "/System/Library/CoreServices/Finder.app";
        const url = foundation.Url.initFilePath(finder) catch return null;
        return url.autorelease();
    }

    pub fn previewItemTitle(_: *@This()) ?foundation.String {
        return .literal("Finder, as it is called here");
    }
});

const Controller = objc.Subclass(.{
    .name = "MacZigTestPreviewController",
    .superclass = appkit.Responder,
    .protocols = .{
        quicklook.PreviewPanelController,
        quicklook.PreviewPanelDataSource,
        quicklook.PreviewPanelDelegate,
    },
}, struct {
    item: ?quicklook.PreviewItem = null,
    counted: usize = 0,

    pub fn @"acceptsPreviewPanelControl:"(_: *@This(), _: quicklook.PreviewPanel) bool {
        return true;
    }

    pub fn @"beginPreviewPanelControl:"(self: objc.Object, panel: quicklook.PreviewPanel) void {
        panel.setDataSource(.from(self));
        panel.setDelegate(self);
    }

    pub fn @"endPreviewPanelControl:"(_: *@This(), panel: quicklook.PreviewPanel) void {
        panel.setDataSource(null);
        panel.setDelegate(null);
    }

    pub fn @"numberOfPreviewItemsInPreviewPanel:"(
        self: *@This(),
        _: quicklook.PreviewPanel,
    ) objc.Integer {
        self.counted += 1;
        return 1;
    }

    pub fn @"previewPanel:previewItemAtIndex:"(
        self: *@This(),
        _: quicklook.PreviewPanel,
        index: objc.Integer,
    ) ?quicklook.PreviewItem {
        std.debug.assert(index == 0);
        return self.item;
    }

    pub fn @"previewPanel:sourceFrameOnScreenForPreviewItem:"(
        _: *@This(),
        _: quicklook.PreviewPanel,
        _: ?quicklook.PreviewItem,
    ) cg.Rect {
        return .init(1, 2, 3, 4);
    }
});

test "the panel is one for the program, and shows what its data source has" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    _ = appkit.Application.sharedApplication();
    const panel = quicklook.PreviewPanel.sharedPreviewPanel().?; // Made when first asked for.
    try std.testing.expect(quicklook.PreviewPanel.sharedPreviewPanelExists());
    try std.testing.expect(panel.object.eql(quicklook.PreviewPanel.sharedPreviewPanel().?.object));
    try std.testing.expect(!panel.into(appkit.Window).isVisible());
    try std.testing.expect(!panel.isInFullScreenMode());
    try std.testing.expectEqual(null, panel.currentController());

    const item = Item.new();
    defer item.release();
    const controller = Controller.new();
    defer controller.release();
    controller.state().item = item.into(quicklook.PreviewItem);
    const control = controller.into(quicklook.PreviewPanelController);
    try std.testing.expect(control.acceptsPreviewPanelControl(panel));
    control.beginPreviewPanelControl(panel);
    try std.testing.expect(panel.dataSource().?.object.eql(controller.object));
    try std.testing.expect(panel.delegate().?.eql(controller.object));
    // Hidden, it asks nothing. These are the calls that it makes once it is shown.
    panel.reloadData();
    try std.testing.expectEqual(0, controller.state().counted);
    const source = panel.dataSource().?;
    try std.testing.expectEqual(1, source.numberOfPreviewItemsInPreviewPanel(panel));
    const shown = source.previewPanelPreviewItemAtIndex(panel, 0).?;
    const file = shown.previewItemURL().?; // The item always has one.
    try std.testing.expect(file.lastPathComponent().?.eql(.literal("Finder.app")));
    try std.testing.expect(shown.previewItemTitle().?.hasPrefix(.literal("Finder, as")));
    const delegate = controller.into(quicklook.PreviewPanelDelegate);
    const frame = delegate.previewPanelSourceFrameOnScreenForPreviewItem(panel, shown);
    try std.testing.expectEqual(cg.Rect.init(1, 2, 3, 4), frame);
    control.endPreviewPanelControl(panel);
    try std.testing.expectEqual(null, panel.dataSource());
    try std.testing.expectEqual(null, panel.delegate());
}

test "a file's URL is an item as it is" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    const url = try foundation.Url.initFilePath("/System/Library/CoreServices/Finder.app");
    defer url.deinit();
    const item = quicklook.PreviewItem.from(url.object);
    try std.testing.expect(item.previewItemURL().?.object.eql(url.object));
}

/// Never called, since it would show the panel: that it compiles shows that the panel is one of
/// AppKit's.
fn showPanel() void {
    const panel = quicklook.PreviewPanel.sharedPreviewPanel().?; // Quick Look always has one.
    panel.updateController();
    panel.into(appkit.Window).makeKeyAndOrderFront(null);
    std.debug.assert(panel.enterFullScreenModeWithOptions(null, null));
    panel.exitFullScreenModeWithOptions(null);
}

test "showing the panel compiles" {
    std.mem.doNotOptimizeAway(&showPanel);
    try std.testing.expectEqual(appkit.Panel, quicklook.PreviewPanel.Super);
}
