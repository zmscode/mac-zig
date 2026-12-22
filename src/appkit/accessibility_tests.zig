//! What assistive programs are told: roles, elements, and methods written in Zig.
//!
//! No assistive program is started, and asking as one needs the user's permission. Where AppKit has
//! a public function that asks an element itself, the tests go through that: for its role, for its
//! children, and for what is at a point. The rest is called through the wrappers.

const std = @import("std");
const objc = @import("../objc/objc.zig");
const foundation = @import("../foundation/foundation.zig");
const cg = @import("../cg/cg.zig");
const appkit = @import("appkit.zig");

const Accessibility = appkit.Accessibility;
const AccessibilityObject = appkit.AccessibilityObject;
const Objects = foundation.Array(objc.Object);
const Role = appkit.AccessibilityRole;
const String = foundation.String;

test "a role, a subrole, a notification and an attribute are the system's strings" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    try std.testing.expect(Role.button().string().eql(.literal("AXButton")));
    try std.testing.expect(Role.staticText().string().eql(.literal("AXStaticText")));
    const toggle = appkit.AccessibilitySubrole.@"switch"();
    try std.testing.expect(toggle.string().eql(.literal("AXSwitch")));
    const changed = appkit.AccessibilityNotificationName.focusedUIElementChanged();
    try std.testing.expect(changed.string().eql(.literal("AXFocusedUIElementChanged")));
    const title = appkit.AccessibilityAttributeName.title();
    try std.testing.expect(title.string().eql(.literal("AXTitle")));
    const bounds = appkit.AccessibilityParameterizedAttributeName.boundsForRange();
    try std.testing.expect(bounds.string().eql(.literal("AXBoundsForRange")));

    // The same text is the same role, whoever made the string.
    try std.testing.expect(Role.from(.literal("AXButton")).eql(.button()));
    try std.testing.expect(!Role.button().eql(.link()));
    // The system has words for a role that it knows, and different ones with a subrole.
    const button = appkit.all.accessibilityRoleDescription(.button(), null).?;
    const close = appkit.all.accessibilityRoleDescription(.button(), .closeButton()).?;
    try std.testing.expect(button.length() > 0);
    try std.testing.expect(!button.eql(close));
}

/// A window at (100, 100) that is never shown.
fn hiddenWindow() appkit.Window {
    _ = appkit.Application.sharedApplication();
    const window = appkit.Window.alloc().initWithContentRectStyleMaskBackingDefer(
        .init(100, 100, 200, 120),
        .borderless,
        .buffered,
        true,
    );
    window.setReleasedWhenClosed(false);
    std.debug.assert(!window.isVisible());
    return window;
}

test "an element is where its place in its parent puts it, and has the children it is given" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    const window = hiddenWindow();
    defer window.release();
    const view = appkit.View.alloc().initWithFrame(.init(0, 0, 200, 120));
    defer view.release();
    window.setContentView(view);

    const made = appkit.AccessibilityElement.accessibilityElementWithRoleFrameLabelParent(
        .group(),
        .init(0, 0, 0, 0),
        .literal("Colours"),
        view.object,
    );
    const group = appkit.AccessibilityElement.from(made);
    group.setAccessibilityFrameInParentSpace(.init(10, 20, 30, 40));
    const told = Accessibility.from(made);
    try std.testing.expect(told.accessibilityRole().?.eql(.group()));
    try std.testing.expect(told.accessibilityLabel().?.eql(.literal("Colours")));
    try std.testing.expect(told.accessibilityParent().?.eql(view.object));
    const on_screen = cg.Rect.init(110, 120, 30, 40);
    try std.testing.expectEqual(on_screen, told.accessibilityFrame());
    try std.testing.expectEqual(
        on_screen,
        appkit.all.accessibilityFrameInView(view, .init(10, 20, 30, 40)),
    );

    const swatch = appkit.AccessibilityElement.new();
    defer swatch.release();
    group.accessibilityAddChildElement(swatch);
    const children = told.accessibilityChildren().?;
    try std.testing.expectEqual(1, children.count());
    try std.testing.expect(children.at(0).?.eql(swatch.object));
    const parent = Accessibility.from(swatch.object).accessibilityParent().?;
    try std.testing.expect(parent.eql(made));
    try std.testing.expectEqual(0, AccessibilityObject.from(made).accessibilityIndexOfChild(
        swatch.object,
    ));

    const slider = Accessibility.from(swatch.object);
    slider.setAccessibilityOrientation(.vertical);
    try std.testing.expectEqual(
        appkit.AccessibilityOrientation.vertical,
        slider.accessibilityOrientation(),
    );
}

/// A button that is drawn by the view around it.
const Button = objc.Subclass(.{
    .name = "MacZigTestAccessibleButton",
    .superclass = appkit.AccessibilityElement,
    .protocols = .{ Accessibility, AccessibilityObject },
}, struct {
    pressed: usize = 0,

    pub fn isAccessibilityElement(_: *@This()) bool {
        return true;
    }

    pub fn accessibilityRole(_: *@This()) ?Role {
        return .button();
    }

    pub fn accessibilityLabel(_: *@This()) ?String {
        return .literal("Save");
    }

    pub fn accessibilityPerformPress(self: *@This()) bool {
        self.pressed += 1;
        return true;
    }

    pub fn accessibilityNotifiesWhenDestroyed(_: *@This()) bool {
        return true;
    }
});

test "AppKit describes an element by the role that it gives in Zig" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    const button = Button.new();
    defer button.release();
    const words = appkit.all.accessibilityRoleDescriptionForUIElement(button.object).?;
    try std.testing.expect(words.eql(appkit.all.accessibilityRoleDescription(.button(), null).?));
    try std.testing.expect(!words.eql(appkit.all.accessibilityRoleDescription(.link(), null).?));
    const element = Accessibility.from(button.object);
    try std.testing.expect(element.accessibilityLabel().?.eql(.literal("Save")));
    try std.testing.expectEqual(0, button.state().pressed);
    try std.testing.expect(element.accessibilityPerformPress());
    try std.testing.expectEqual(1, button.state().pressed);

    // Nobody listens for these, so all there is to see is that AppKit takes them.
    try std.testing.expect(
        AccessibilityObject.from(button.object).accessibilityNotifiesWhenDestroyed(),
    );
    appkit.all.accessibilityPostNotification(button.object, .titleChanged());
    appkit.all.accessibilityPostNotification(button.object, .uiElementDestroyed());
}

/// A view that draws a button at its left, and has it answer for itself.
const Toolbar = objc.Subclass(.{
    .name = "MacZigTestAccessibleToolbar",
    .superclass = appkit.View,
    .protocols = .{ Accessibility, AccessibilityObject },
}, struct {
    button: ?objc.Object = null,
    /// Without this, AppKit gives what is inside in the view's place.
    is_element: bool = true,

    pub fn isAccessibilityElement(self: *@This()) bool {
        return self.is_element;
    }

    pub fn accessibilityRole(_: *@This()) ?Role {
        return .toolbar();
    }

    pub fn accessibilityChildren(self: *@This()) ?Objects {
        const button = self.button orelse return null;
        return Objects.init(&.{button}).autorelease();
    }

    pub fn @"accessibilityHitTest:"(self: *@This(), point: cg.Point) ?objc.Object {
        const button = self.button orelse return null;
        const frame = Accessibility.from(button).accessibilityFrame();
        return if (frame.contains(point)) button else null;
    }

    pub fn accessibilityFocusedUIElement(self: *@This()) ?objc.Object {
        return self.button;
    }
});

test "a window finds the elements inside a view through the view's own methods" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    const window = hiddenWindow();
    defer window.release();
    const button = Button.new();
    defer button.release();
    const toolbar = Toolbar.initWith("initWithFrame:", .{.init(0, 0, 200, 120)});
    defer toolbar.release();
    toolbar.state().button = button.object;
    const view = appkit.View.from(toolbar.object);
    window.setContentView(view);
    Accessibility.from(button.object).setAccessibilityParent(view.object);
    button.into(appkit.AccessibilityElement).setAccessibilityFrameInParentSpace(
        .init(0, 0, 50, 120),
    );

    const children = Accessibility.from(window.object).accessibilityChildren().?;
    try std.testing.expect(children.contains(view.object));
    const views = Objects.init(&.{view.object});
    defer views.deinit();
    const itself = appkit.all.accessibilityUnignoredChildren(views);
    try std.testing.expectEqual(1, itself.count());
    try std.testing.expect(itself.at(0).?.eql(view.object));
    toolbar.state().is_element = false;
    const inside = appkit.all.accessibilityUnignoredChildren(views);
    try std.testing.expectEqual(1, inside.count());
    try std.testing.expect(inside.at(0).?.eql(button.object));
    toolbar.state().is_element = true;

    const outer = AccessibilityObject.from(window.object);
    const hit = outer.accessibilityHitTest(.init(110, 150)).?;
    try std.testing.expect(hit.eql(button.object));
    // Beside the button, the view has no element to give.
    const missed = outer.accessibilityHitTest(.init(290, 150));
    try std.testing.expect(missed == null or !missed.?.eql(button.object));
    const focused = AccessibilityObject.from(view.object).accessibilityFocusedUIElement().?;
    try std.testing.expect(focused.eql(button.object));
}

test "a custom action does what its block or its target's method does" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    const Handler = objc.Block(struct { asked: *usize }, fn () bool);
    var asked: usize = 0;
    var handler = Handler.init(.{ .asked = &asked }, struct {
        fn archive(captures: *const Handler.Captures) bool {
            captures.asked.* += 1;
            return true;
        }
    }.archive);
    const archive = appkit.AccessibilityCustomAction.alloc().initWithNameHandler(
        .literal("Archive"),
        handler.ref(),
    );
    defer archive.release();
    try std.testing.expect(archive.name().eql(.literal("Archive")));
    try std.testing.expect(archive.handler().?.call(.{}));
    try std.testing.expectEqual(1, asked);

    const button = Button.new();
    defer button.release();
    const press = appkit.AccessibilityCustomAction.alloc().initWithNameTargetSelector(
        .literal("Press"),
        button.object,
        objc.sel("accessibilityPerformPress"),
    );
    defer press.release();
    try std.testing.expect(press.target().?.eql(button.object));
    try std.testing.expect(press.target().?.msgSend(bool, "accessibilityPerformPress", .{}));
    try std.testing.expectEqual(1, button.state().pressed);

    const element = Accessibility.from(button.object);
    const actions = foundation.Array(appkit.AccessibilityCustomAction).init(&.{ archive, press });
    defer actions.deinit();
    element.setAccessibilityCustomActions(actions);
    const kept = element.accessibilityCustomActions().?;
    try std.testing.expectEqual(2, kept.count());
    try std.testing.expect(kept.at(0).?.object.eql(archive.object));
    try std.testing.expect(kept.at(1).?.object.eql(press.object));
}

/// Speaks through VoiceOver when that is on, so it is compiled and not called.
fn announce(text: String) void {
    const Info = foundation.Dictionary(objc.Object, objc.Object);
    const info = Info.init(
        &.{appkit.all.accessibilityAnnouncementKey().object},
        &.{text.object},
    );
    defer info.deinit();
    appkit.all.accessibilityPostNotificationWithUserInfo(
        appkit.Application.sharedApplication().object,
        .announcementRequested(),
        info,
    );
}

test "an announcement compiles, and is not made" {
    std.mem.doNotOptimizeAway(&announce);
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    const key = appkit.all.accessibilityAnnouncementKey();
    try std.testing.expect(key.eql(.literal("AXAnnouncementKey")));
}
