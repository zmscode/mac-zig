//! [Quick Look UI](https://developer.apple.com/documentation/quicklookui): the
//! panel that shows a file without opening it, as the space bar does in
//! Finder -- reached as `mac.quicklookui`, under `-Dquicklookui`.
//!
//! A program has one panel, and it belongs to whatever in the responder chain
//! says that it wants it. So a view, a window or a window's delegate answers
//! three methods, and gives the panel its data source while it has it:
//!
//! ```zig
//! const quicklook = mac.quicklookui;
//!
//! const Files = objc.Subclass(.{
//!     .name = "FilesView",
//!     .superclass = appkit.View,
//!     .protocols = .{ quicklook.PreviewPanelController, quicklook.PreviewPanelDataSource },
//! }, struct {
//!     // ... acceptsPreviewPanelControl:, beginPreviewPanelControl: (which calls
//!     // panel.setDataSource), endPreviewPanelControl: (which sets it to null),
//!     // numberOfPreviewItemsInPreviewPanel: and previewPanel:previewItemAtIndex:
//! });
//!
//! const panel = quicklook.PreviewPanel.sharedPreviewPanel().?;
//! panel.into(appkit.Window).makeKeyAndOrderFront(null);
//! ```
//!
//! An item is a `PreviewItem`: a file's URL is one already,
//! `.from(url.object)`, and a class of your own can give it a title.
//!
//! The headers do not say what can be null, so everything that a method takes
//! or answers is an optional here. A method in Zig may take `PreviewPanel`
//! without the `?`: Quick Look always passes one.

const objc = @import("../objc/objc.zig");
const generated = @import("generated.zig");

/// True when the package was built with `-Dquicklookui` (the default).
pub const enabled = true;

/// Everything generated.
pub const all = generated;

/// The panel. It is an `appkit.Panel`, and there is one for each program.
pub const PreviewPanel = generated.PreviewPanel;

// For an `objc.Subclass`'s `.protocols`.
pub const PreviewPanelDataSource = generated.PreviewPanelDataSource;
/// Takes the events that the panel does not want, and says where on the screen an item zooms from.
/// It is also the panel's window delegate: list `appkit.WindowDelegate` too, to have those methods
/// checked.
pub const PreviewPanelDelegate = generated.PreviewPanelDelegate;
pub const PreviewItem = generated.PreviewItem;

/// What something in the responder chain implements to be given the panel.
///
/// Written by hand, because the SDK declares these as methods that any object may have, and not as
/// a protocol. An `objc.Subclass` that lists it has its methods checked all the same.
pub const PreviewPanelController = extern struct {
    object: objc.Object,

    const Self = @This();
    pub const Super = objc.Object;
    /// The name of the SDK's category.
    pub const protocol_name = "QLPreviewPanelController";

    /// An object that came from elsewhere, taken to have the three methods.
    pub fn from(object: objc.Object) Self {
        return .{ .object = object };
    }

    /// Whether this object wants the panel. Quick Look asks, going up the responder chain.
    pub fn acceptsPreviewPanelControl(self: Self, panel: ?PreviewPanel) bool {
        return self.object.msgSend(bool, "acceptsPreviewPanelControl:", .{panel});
    }

    /// Hands the panel over: the object sets the data source and the delegate now.
    pub fn beginPreviewPanelControl(self: Self, panel: ?PreviewPanel) void {
        return self.object.msgSend(void, "beginPreviewPanelControl:", .{panel});
    }

    /// Takes the panel away: the object clears what it set.
    pub fn endPreviewPanelControl(self: Self, panel: ?PreviewPanel) void {
        return self.object.msgSend(void, "endPreviewPanelControl:", .{panel});
    }

    /// Each method's signature, for `objc.Subclass` to check against.
    pub const signatures = struct {
        pub const @"-acceptsPreviewPanelControl:" = fn (?PreviewPanel) bool;
        pub const @"-beginPreviewPanelControl:" = fn (?PreviewPanel) void;
        pub const @"-endPreviewPanelControl:" = fn (?PreviewPanel) void;
    };
};

test {
    _ = @import("tests.zig");
}
