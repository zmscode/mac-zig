//! What AppKit asks any object for on behalf of an assistive program, and which no protocol in the
//! SDK declares -- reached as `appkit.AccessibilityObject`.

const objc = @import("../objc/objc.zig");
const foundation = @import("../foundation/foundation.zig");
const cg = @import("../cg/cg.zig");

/// Finds the element at a point, and the one with the focus.
///
/// Written by hand, because the SDK declares these as methods that any object may have, and not as
/// a protocol. An `objc.Subclass` that lists it, beside `appkit.Accessibility`, has its methods
/// checked all the same.
pub const AccessibilityObject = extern struct {
    object: objc.Object,

    const Self = @This();
    pub const Super = objc.Object;
    /// No protocol of the SDK's: its category has the name of the real `NSAccessibility` protocol.
    pub const protocol_name = "MacZigAccessibilityObject";

    /// An object that came from elsewhere. Every `NSObject` has these methods.
    pub fn from(object: objc.Object) Self {
        return .{ .object = object };
    }

    /// The deepest element at `point`, which is on the screen and is taken to be in this one.
    pub fn accessibilityHitTest(self: Self, point: cg.Point) ?objc.Object {
        return self.object.msgSend(?objc.Object, "accessibilityHitTest:", .{point});
    }

    /// The deepest element with the focus, which is taken to be in this one.
    pub fn accessibilityFocusedUIElement(self: Self) ?objc.Object {
        return self.object.msgSend(?objc.Object, "accessibilityFocusedUIElement", .{});
    }

    /// The place of `child` among the children, or `foundation.not_found`.
    pub fn accessibilityIndexOfChild(self: Self, child: objc.Object) objc.UInteger {
        return self.object.msgSend(objc.UInteger, "accessibilityIndexOfChild:", .{child});
    }

    /// Whether this object says when it goes, with `.uiElementDestroyed()`. One that is no view,
    /// window or cell must, before it may post any notification.
    pub fn accessibilityNotifiesWhenDestroyed(self: Self) bool {
        return self.object.msgSend(bool, "accessibilityNotifiesWhenDestroyed", .{});
    }

    /// Each method's signature, for `objc.Subclass` to check against.
    pub const signatures = struct {
        pub const @"-accessibilityHitTest:" = fn (cg.Point) ?objc.Object;
        pub const @"-accessibilityFocusedUIElement" = fn () ?objc.Object;
        pub const @"-accessibilityIndexOfChild:" = fn (objc.Object) objc.UInteger;
        pub const @"-accessibilityNotifiesWhenDestroyed" = fn () bool;
    };
};
