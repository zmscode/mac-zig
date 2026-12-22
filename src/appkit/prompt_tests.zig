//! Prompts and menus: alerts, panels, sheets, and what a pasteboard holds.
//!
//! None is put in front of the user. Alerts and panels are made and asked about, the sheet is a
//! transparent window of the test's own, and the pasteboards have names of their own.

const std = @import("std");
const objc = @import("../objc/objc.zig");
const foundation = @import("../foundation/foundation.zig");
const cg = @import("../cg/cg.zig");
const appkit = @import("appkit.zig");
// Not the namespace, which the build can leave out.
const types = @import("../uniformtypeidentifiers/generated.zig");

const String = foundation.String;

test "an alert numbers its buttons as the responses say, and gives them their keys" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    _ = appkit.Application.sharedApplication();

    const alert = appkit.Alert.new();
    defer alert.release();
    try std.testing.expectEqual(appkit.AlertStyle.warning, alert.alertStyle());
    alert.setAlertStyle(.critical);
    try std.testing.expectEqual(appkit.AlertStyle.critical, alert.alertStyle());
    alert.setMessageText(.literal("Save the changes?"));
    try std.testing.expect(alert.messageText().eql(.literal("Save the changes?")));

    _ = alert.addButtonWithTitle(.literal("Save"));
    _ = alert.addButtonWithTitle(.literal("Cancel"));
    _ = alert.addButtonWithTitle(.literal("Delete"));
    const responses = [_]appkit.ModalResponse{
        .alert_first_button_return,
        .alert_second_button_return,
        .alert_third_button_return,
    };
    const buttons = alert.buttons();
    try std.testing.expectEqual(responses.len, buttons.count());
    for (responses, 0..) |response, index| {
        try std.testing.expectEqual(@backingInt(response), buttons.at(index).?.tag());
    }
    // Return for the first, and Escape for the one called Cancel.
    try std.testing.expect(buttons.at(0).?.keyEquivalent().eql(.literal("\r")));
    try std.testing.expect(buttons.at(1).?.keyEquivalent().eql(.literal("\x1b")));
    const delete = buttons.at(2).?;
    delete.setHasDestructiveAction(true);
    try std.testing.expect(delete.hasDestructiveAction());
    try std.testing.expect(delete.title().eql(.literal("Delete")));

    alert.setShowsSuppressionButton(true);
    const suppression = alert.suppressionButton().?; // It was just asked for.
    try std.testing.expectEqual(appkit.ControlStateValue.off, suppression.state());
    suppression.setState(.on);
    try std.testing.expectEqual(appkit.ControlStateValue.on, suppression.state());
}

const PanelDelegate = objc.Subclass(.{
    .name = "MacZigTestPanelDelegate",
    .protocols = .{ appkit.OpenSavePanelDelegate, appkit.AlertDelegate },
}, struct {
    asked: usize = 0,
    helped: usize = 0,

    const State = @This();

    pub fn @"panel:shouldEnableURL:"(self: *State, _: objc.Object, url: foundation.Url) bool {
        self.asked += 1;
        return url.lastPathComponent().?.hasSuffix(.literal(".zig"));
    }

    pub fn @"panel:didSelectType:"(self: *State, _: objc.Object, _: ?types.Type) void {
        self.asked += 1;
    }

    pub fn @"alertShowHelp:"(self: *State, _: appkit.Alert) bool {
        self.helped += 1;
        return true;
    }
});

test "an open panel keeps what it is told, and its delegate's methods can be called" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    _ = appkit.Application.sharedApplication();

    const panel = appkit.OpenPanel.openPanel();
    panel.setCanChooseDirectories(true);
    panel.setAllowsMultipleSelection(true);
    try std.testing.expect(panel.canChooseDirectories());
    try std.testing.expect(panel.allowsMultipleSelection());
    try std.testing.expect(!panel.isVisible());

    const allowed = foundation.Array(types.Type).init(&.{
        types.Type.typeWithFilenameExtension(.literal("png")).?, // The system declares both.
        types.Type.typeWithFilenameExtension(.literal("txt")).?,
    });
    defer allowed.deinit();
    panel.setAllowedContentTypes(allowed);
    const kept = panel.allowedContentTypes();
    try std.testing.expectEqual(2, kept.count());
    try std.testing.expect(kept.at(0).?.identifier().eql(.literal("public.png")));

    const delegate = PanelDelegate.new();
    defer delegate.release();
    panel.setDelegate(delegate.into(appkit.OpenSavePanelDelegate));
    defer panel.setDelegate(null);
    const set = panel.delegate().?; // It was just set.
    const source = try foundation.Url.initFilePath("/tmp/main.zig");
    defer source.deinit();
    const other = try foundation.Url.initFilePath("/tmp/main.c");
    defer other.deinit();
    try std.testing.expect(set.panelShouldEnableURL(panel.object, source));
    try std.testing.expect(!set.panelShouldEnableURL(panel.object, other));
    set.panelDidSelectType(panel.object, null);
    try std.testing.expectEqual(3, delegate.state().asked);
}

test "a save panel keeps its name, folder and type" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    _ = appkit.Application.sharedApplication();
    const panel = appkit.SavePanel.savePanel();
    panel.setNameFieldStringValue(.literal("notes.txt"));
    try std.testing.expect(panel.nameFieldStringValue().eql(.literal("notes.txt")));
    panel.setPrompt(.literal("Export"));
    try std.testing.expect(panel.prompt().eql(.literal("Export")));
    panel.setCanCreateDirectories(false);
    try std.testing.expect(!panel.canCreateDirectories());
    try std.testing.expect(!panel.isVisible());
}

test "an alert asks its delegate for help" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    _ = appkit.Application.sharedApplication();
    const delegate = PanelDelegate.new();
    defer delegate.release();
    const alert = appkit.Alert.new();
    defer alert.release();
    alert.setDelegate(delegate.into(appkit.AlertDelegate));
    defer alert.setDelegate(null);
    try std.testing.expect(alert.delegate().?.alertShowHelp(alert));
    try std.testing.expectEqual(1, delegate.state().helped);
}

/// A borderless window that nobody can see.
fn createHiddenWindow() appkit.Window {
    const window = appkit.Window.alloc().initWithContentRectStyleMaskBackingDefer(
        .init(0, 0, 60, 40),
        .borderless,
        .buffered,
        false,
    );
    window.setReleasedWhenClosed(false);
    window.setAnimationBehavior(.none);
    window.setAlphaValue(0);
    return window;
}

test "a sheet hands its response to the completion handler" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    _ = appkit.Application.sharedApplication();
    const parent = createHiddenWindow();
    defer parent.release();
    const sheet = createHiddenWindow();
    defer sheet.release();
    parent.orderFront(null);
    defer parent.orderOut(null);

    const Handler = objc.Block(
        struct { answer: *?appkit.ModalResponse },
        fn (appkit.ModalResponse) void,
    );
    const answers = [_]appkit.ModalResponse{
        .ok, .cancel, .stop, .alert_third_button_return, @fromBackingInt(1003),
    };
    for (answers) |expected| {
        var answer: ?appkit.ModalResponse = null;
        var handler = Handler.init(.{ .answer = &answer }, struct {
            fn ended(captures: *const Handler.Captures, response: appkit.ModalResponse) void {
                captures.answer.* = response;
            }
        }.ended);
        parent.beginSheetCompletionHandler(sheet, handler.ref());
        try std.testing.expectEqual(sheet.object.value, parent.attachedSheet().?.object.value);
        parent.endSheetReturnCode(sheet, expected);
        sheet.orderOut(null);
        const loop = foundation.all.RunLoop.currentRunLoop();
        for (0..100) |_| {
            if (answer != null) break;
            loop.runUntilDate(.dateWithTimeIntervalSinceNow(0.02));
        }
        try std.testing.expectEqual(expected, answer);
    }
}

const Validator = objc.Subclass(.{
    .name = "MacZigTestValidator",
    .protocols = .{appkit.MenuItemValidation},
}, struct {
    pub fn @"validateMenuItem:"(_: *@This(), item: appkit.MenuItem) bool {
        item.setState(if (item.tag() == 1) .on else .mixed);
        return item.tag() == 1;
    }

    pub fn @"choose:"(_: *@This(), _: ?objc.Object) void {}
});

test "a menu asks its items' target which of them to enable" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    _ = appkit.Application.sharedApplication();
    const target = Validator.new();
    defer target.release();
    const menu = appkit.Menu.new();
    defer menu.release();
    var items: [2]appkit.MenuItem = undefined;
    for (&items, 0..) |*item, tag| {
        item.* = menu.addItemWithTitleActionKeyEquivalent(
            .literal("Choose"),
            objc.sel("choose:"),
            .literal(""),
        );
        item.setTag(@intCast(tag));
        item.setTarget(target.object);
    }
    menu.update(); // As it does before it opens.
    try std.testing.expect(!items[0].isEnabled());
    try std.testing.expect(items[1].isEnabled());
    try std.testing.expectEqual(appkit.ControlStateValue.mixed, items[0].state());
    try std.testing.expectEqual(appkit.ControlStateValue.on, items[1].state());
}

const Provider = objc.Subclass(.{
    .name = "MacZigTestProvider",
    .protocols = .{appkit.PasteboardItemDataProvider},
}, struct {
    provided: usize = 0,

    pub fn @"pasteboard:item:provideDataForType:"(
        self: *@This(),
        _: ?appkit.Pasteboard,
        item: appkit.PasteboardItem,
        kind: String,
    ) void {
        self.provided += 1;
        // The answer is what the test reads back.
        std.debug.assert(item.setStringForType(.literal("provided"), kind));
    }
});

test "a pasteboard's items keep several types each, and can provide one when asked" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    const pasteboard = appkit.Pasteboard.pasteboardWithUniqueName();
    defer pasteboard.releaseGlobally();
    const text = appkit.all.pasteboardTypeString();
    const html = appkit.all.pasteboardTypeHTML();

    const plain = appkit.PasteboardItem.new();
    defer plain.release();
    try std.testing.expect(plain.setStringForType(.literal("plain"), text));
    try std.testing.expect(plain.setStringForType(.literal("<b>rich</b>"), html));
    const provider = Provider.new();
    defer provider.release();
    const late = appkit.PasteboardItem.new();
    defer late.release();
    const kinds = foundation.Array(objc.Object).init(&.{text.object});
    defer kinds.deinit();
    try std.testing.expect(late.setDataProviderForTypes(
        provider.into(appkit.PasteboardItemDataProvider),
        kinds,
    ));

    _ = pasteboard.clearContents();
    const written = foundation.Array(appkit.PasteboardWriting).init(&.{
        .from(plain.object),
        .from(late.object),
    });
    defer written.deinit();
    try std.testing.expect(pasteboard.writeObjects(written));
    const items = pasteboard.pasteboardItems().?; // It has some.
    try std.testing.expectEqual(2, items.count());
    try std.testing.expect(items.at(0).?.stringForType(html).?.eql(.literal("<b>rich</b>")));
    try std.testing.expect(items.at(0).?.stringForType(text).?.eql(.literal("plain")));
    try std.testing.expectEqual(0, provider.state().provided);
    try std.testing.expect(items.at(1).?.stringForType(text).?.eql(.literal("provided")));
    try std.testing.expectEqual(1, provider.state().provided);
}

/// Never called, since each would put a prompt on the screen: that it compiles shows that the
/// handlers and responses have their types.
fn showPrompts(window: appkit.Window, handler: objc.BlockRef(fn (appkit.ModalResponse) void)) void {
    const alert = appkit.Alert.new();
    defer alert.release();
    alert.beginSheetModalForWindowCompletionHandler(window, handler);
    std.debug.assert(alert.runModal() != .stop);
    const panel = appkit.OpenPanel.openPanel();
    panel.beginSheetModalForWindowCompletionHandler(window, handler);
    panel.beginWithCompletionHandler(handler);
    std.debug.assert(panel.runModal() == .ok or panel.urls().count() == 0);
}

test "the calls that show a prompt compile, and answer with a typed response" {
    std.mem.doNotOptimizeAway(&showPrompts);
    const Run = fn () appkit.ModalResponse;
    try std.testing.expectEqual(Run, appkit.Alert.signatures.@"-runModal");
    try std.testing.expectEqual(Run, appkit.SavePanel.signatures.@"-runModal");
    // As wide as the `NSInteger` that AppKit passes.
    try std.testing.expectEqual(@sizeOf(objc.Integer), @sizeOf(appkit.ModalResponse));
}
