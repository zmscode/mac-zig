//! QuickLookUI wrappers generated from the macOS SDK by `zig build generate`,
//! from the manifest in `tools/objc_gen/quicklookui.zig`. Do not edit: add to the
//! manifest and regenerate, or write a hand-made wrapper beside this file.
//!
//! R8 exception: this file MAY be generated, because the SDK declares more methods than
//! can be kept right by hand. It MUST be changed only by changing the generator or its
//! manifest.
//!
//! R9 exception: a parameter MAY be a many-item pointer or a C function pointer, and a C
//! function MAY be reached through the pointer `@extern` gives, because that is what the C
//! API takes. A caller MUST pass an array with at least as many items as the count beside
//! it.
//!
//! R5 exception: a function MAY have no assertion, because each one only converts its
//! arguments and hands them to the Objective-C runtime or a C function. What it could check
//! comes from foreign code, which errors, not assertions, deal with.
//!
//! R11 exception: a line MAY be longer than 100 columns, because some selectors and the
//! method names made from them are longer than that, and neither can be broken. The
//! generator MUST break every other line that is too long.

const objc = @import("../objc/objc.zig");
const foundation = @import("../foundation/foundation.zig");
const cg = @import("../cg/cg.zig");
// Snake case, which no generated method is: `-[MTLTexture iosurface]`
// would otherwise hide it.
const io_surface = @import("../iosurface/iosurface.zig");
const core_video = @import("../corevideo/corevideo.zig");
const core_media = @import("../coremedia/coremedia.zig");
// The generated file, not the namespace, which the build can leave out.
const uniform_types = @import("../uniformtypeidentifiers/generated.zig");
const app_kit = @import("../appkit/generated.zig");

/// Whether `Descendant` is `Ancestor`, or inherits from it.
fn inherits(comptime Descendant: type, comptime Ancestor: type) bool {
    if (Ancestor == objc.Object) return true;
    comptime var current: type = Descendant;
    // No class in the SDK has anywhere near this many ancestors.
    inline for (0..64) |_| {
        if (current == Ancestor) return true;
        if (current.Super == objc.Object) return false;
        current = current.Super;
    }
    @compileError(@typeName(Descendant) ++ " has too many ancestors");
}

fn lookUp(comptime name: [:0]const u8) objc.Class {
    return objc.getClass(name) orelse @panic(
        name ++ " is not in this version of macOS, or " ++ framework ++ " is not linked",
    );
}

const framework = "QuickLookUI";

/// Every constant and C function is linked weakly: one that a newer SDK
/// declares and the running macOS lacks leaves the program able to start,
/// and panics only if it is used.
fn missing(comptime name: []const u8) noreturn {
    @panic(name ++ " is not in this version of macOS");
}

/// `QLPreviewPanel`, a subclass of `NSPanel`.
pub const PreviewPanel = extern struct {
    object: objc.Object,

    const Self = @This();
    pub const Super = app_kit.Panel;
    pub const class_name = "QLPreviewPanel";

    pub fn class() objc.Class {
        return lookUp(class_name);
    }

    /// Whether the running macOS has this class. Without it, `class`
    /// panics, and so does everything that makes an instance.
    pub fn classExists() bool {
        return objc.getClass(class_name) != null;
    }

    /// An uninitialised instance, for an `init...` method. Yours.
    pub fn alloc() Self {
        return class().msgSend(Self, "alloc", .{});
    }

    /// `[[QLPreviewPanel alloc] init]`. Yours.
    pub fn new() Self {
        return class().msgSend(Self, "new", .{});
    }

    /// An object that came from elsewhere, taken to be a
    /// `QLPreviewPanel`.
    pub fn from(object: objc.Object) Self {
        return .{ .object = object };
    }

    /// This object as a superclass's wrapper, or `objc.Object`.
    pub fn into(self: Self, comptime T: type) T {
        if (!comptime inherits(Self, T)) {
            @compileError(class_name ++ " does not inherit from " ++ @typeName(T));
        }
        return objc.abi.wrap(T, self.object);
    }

    pub fn retain(self: Self) Self {
        return .{ .object = self.object.retain() };
    }

    pub fn release(self: Self) void {
        self.object.release();
    }

    pub fn autorelease(self: Self) Self {
        return .{ .object = self.object.autorelease() };
    }

    /// `+[QLPreviewPanel sharedPreviewPanel]`
    pub fn sharedPreviewPanel() ?PreviewPanel {
        return class().msgSend(?PreviewPanel, "sharedPreviewPanel", .{});
    }

    /// `+[QLPreviewPanel sharedPreviewPanelExists]`
    pub fn sharedPreviewPanelExists() bool {
        return class().msgSend(bool, "sharedPreviewPanelExists", .{});
    }

    /// `-[QLPreviewPanel updateController]`
    pub fn updateController(self: Self) void {
        return self.object.msgSend(void, "updateController", .{});
    }

    /// `-[QLPreviewPanel reloadData]`
    pub fn reloadData(self: Self) void {
        return self.object.msgSend(void, "reloadData", .{});
    }

    /// `-[QLPreviewPanel refreshCurrentPreviewItem]`
    pub fn refreshCurrentPreviewItem(self: Self) void {
        return self.object.msgSend(void, "refreshCurrentPreviewItem", .{});
    }

    /// `-[QLPreviewPanel enterFullScreenMode:withOptions:]`
    pub fn enterFullScreenModeWithOptions(
        self: Self,
        screen: ?app_kit.Screen,
        options: ?foundation.Dictionary(objc.Object, objc.Object),
    ) bool {
        return self.object.msgSend(bool, "enterFullScreenMode:withOptions:", .{ screen, options });
    }

    /// `-[QLPreviewPanel exitFullScreenModeWithOptions:]`
    pub fn exitFullScreenModeWithOptions(
        self: Self,
        options: ?foundation.Dictionary(objc.Object, objc.Object),
    ) void {
        return self.object.msgSend(void, "exitFullScreenModeWithOptions:", .{options});
    }

    /// `-[QLPreviewPanel currentController]`
    pub fn currentController(self: Self) ?objc.Object {
        return self.object.msgSend(?objc.Object, "currentController", .{});
    }

    /// `-[QLPreviewPanel dataSource]`
    pub fn dataSource(self: Self) ?PreviewPanelDataSource {
        return self.object.msgSend(?PreviewPanelDataSource, "dataSource", .{});
    }

    /// `-[QLPreviewPanel setDataSource:]`
    pub fn setDataSource(self: Self, data_source: ?PreviewPanelDataSource) void {
        return self.object.msgSend(void, "setDataSource:", .{data_source});
    }

    /// `-[QLPreviewPanel currentPreviewItemIndex]`
    pub fn currentPreviewItemIndex(self: Self) objc.Integer {
        return self.object.msgSend(objc.Integer, "currentPreviewItemIndex", .{});
    }

    /// `-[QLPreviewPanel setCurrentPreviewItemIndex:]`
    pub fn setCurrentPreviewItemIndex(self: Self, current_preview_item_index: objc.Integer) void {
        return self.object.msgSend(
            void,
            "setCurrentPreviewItemIndex:",
            .{current_preview_item_index},
        );
    }

    /// `-[QLPreviewPanel currentPreviewItem]`
    pub fn currentPreviewItem(self: Self) ?PreviewItem {
        return self.object.msgSend(?PreviewItem, "currentPreviewItem", .{});
    }

    /// `-[QLPreviewPanel displayState]`
    pub fn displayState(self: Self) ?objc.Object {
        return self.object.msgSend(?objc.Object, "displayState", .{});
    }

    /// `-[QLPreviewPanel setDisplayState:]`
    pub fn setDisplayState(self: Self, display_state: ?objc.Object) void {
        return self.object.msgSend(void, "setDisplayState:", .{display_state});
    }

    /// `-[QLPreviewPanel delegate]`
    pub fn delegate(self: Self) ?objc.Object {
        return self.object.msgSend(?objc.Object, "delegate", .{});
    }

    /// `-[QLPreviewPanel setDelegate:]`
    pub fn setDelegate(self: Self, delegate_: ?objc.Object) void {
        return self.object.msgSend(void, "setDelegate:", .{delegate_});
    }

    /// `-[QLPreviewPanel isInFullScreenMode]`
    pub fn isInFullScreenMode(self: Self) bool {
        return self.object.msgSend(bool, "isInFullScreenMode", .{});
    }

    /// Each method's signature, for `objc.Subclass` to check overrides against.
    pub const signatures = struct {
        pub const @"+sharedPreviewPanel" = fn () ?PreviewPanel;
        pub const @"+sharedPreviewPanelExists" = fn () bool;
        pub const @"-updateController" = fn () void;
        pub const @"-reloadData" = fn () void;
        pub const @"-refreshCurrentPreviewItem" = fn () void;
        pub const @"-enterFullScreenMode:withOptions:" = fn (
            ?app_kit.Screen,
            ?foundation.Dictionary(objc.Object, objc.Object),
        ) bool;
        pub const @"-exitFullScreenModeWithOptions:" = fn (
            ?foundation.Dictionary(objc.Object, objc.Object),
        ) void;
        pub const @"-currentController" = fn () ?objc.Object;
        pub const @"-dataSource" = fn () ?PreviewPanelDataSource;
        pub const @"-setDataSource:" = fn (?PreviewPanelDataSource) void;
        pub const @"-currentPreviewItemIndex" = fn () objc.Integer;
        pub const @"-setCurrentPreviewItemIndex:" = fn (objc.Integer) void;
        pub const @"-currentPreviewItem" = fn () ?PreviewItem;
        pub const @"-displayState" = fn () ?objc.Object;
        pub const @"-setDisplayState:" = fn (?objc.Object) void;
        pub const @"-delegate" = fn () ?objc.Object;
        pub const @"-setDelegate:" = fn (?objc.Object) void;
        pub const @"-isInFullScreenMode" = fn () bool;
    };
};

/// An object conforming to `QLPreviewPanelDataSource`.
/// As an `objc.Subclass` protocol, each method the class implements is
/// checked against it.
pub const PreviewPanelDataSource = extern struct {
    object: objc.Object,

    const Self = @This();
    pub const Super = objc.Object;
    pub const protocol_name = "QLPreviewPanelDataSource";

    /// An object that came from elsewhere, taken to conform to `QLPreviewPanelDataSource`.
    pub fn from(object: objc.Object) Self {
        return .{ .object = object };
    }

    /// This object as a parent protocol's wrapper, or `objc.Object`.
    pub fn into(self: Self, comptime T: type) T {
        if (!comptime inherits(Self, T)) {
            @compileError(protocol_name ++ " does not inherit from " ++ @typeName(T));
        }
        return objc.abi.wrap(T, self.object);
    }

    pub fn retain(self: Self) Self {
        return .{ .object = self.object.retain() };
    }

    pub fn release(self: Self) void {
        self.object.release();
    }

    pub fn autorelease(self: Self) Self {
        return .{ .object = self.object.autorelease() };
    }

    /// `-[QLPreviewPanelDataSource numberOfPreviewItemsInPreviewPanel:]`
    pub fn numberOfPreviewItemsInPreviewPanel(self: Self, panel: ?PreviewPanel) objc.Integer {
        return self.object.msgSend(objc.Integer, "numberOfPreviewItemsInPreviewPanel:", .{panel});
    }

    /// `-[QLPreviewPanelDataSource previewPanel:previewItemAtIndex:]`
    pub fn previewPanelPreviewItemAtIndex(
        self: Self,
        panel: ?PreviewPanel,
        index: objc.Integer,
    ) ?PreviewItem {
        return self.object.msgSend(
            ?PreviewItem,
            "previewPanel:previewItemAtIndex:",
            .{ panel, index },
        );
    }

    /// Each method's signature, for `objc.Subclass` to check overrides against.
    pub const signatures = struct {
        pub const @"-numberOfPreviewItemsInPreviewPanel:" = fn (?PreviewPanel) objc.Integer;
        pub const @"-previewPanel:previewItemAtIndex:" = fn (
            ?PreviewPanel,
            objc.Integer,
        ) ?PreviewItem;
    };
};

/// An object conforming to `QLPreviewPanelDelegate`.
/// As an `objc.Subclass` protocol, each method the class implements is
/// checked against it.
pub const PreviewPanelDelegate = extern struct {
    object: objc.Object,

    const Self = @This();
    pub const Super = objc.Object;
    pub const protocol_name = "QLPreviewPanelDelegate";

    /// An object that came from elsewhere, taken to conform to `QLPreviewPanelDelegate`.
    pub fn from(object: objc.Object) Self {
        return .{ .object = object };
    }

    /// This object as a parent protocol's wrapper, or `objc.Object`.
    pub fn into(self: Self, comptime T: type) T {
        if (!comptime inherits(Self, T)) {
            @compileError(protocol_name ++ " does not inherit from " ++ @typeName(T));
        }
        return objc.abi.wrap(T, self.object);
    }

    pub fn retain(self: Self) Self {
        return .{ .object = self.object.retain() };
    }

    pub fn release(self: Self) void {
        self.object.release();
    }

    pub fn autorelease(self: Self) Self {
        return .{ .object = self.object.autorelease() };
    }

    /// `-[QLPreviewPanelDelegate previewPanel:handleEvent:]`
    pub fn previewPanelHandleEvent(self: Self, panel: ?PreviewPanel, event: ?app_kit.Event) bool {
        return self.object.msgSend(bool, "previewPanel:handleEvent:", .{ panel, event });
    }

    /// `-[QLPreviewPanelDelegate previewPanel:sourceFrameOnScreenForPreviewItem:]`
    pub fn previewPanelSourceFrameOnScreenForPreviewItem(
        self: Self,
        panel: ?PreviewPanel,
        item: ?PreviewItem,
    ) cg.Rect {
        return self.object.msgSend(
            cg.Rect,
            "previewPanel:sourceFrameOnScreenForPreviewItem:",
            .{ panel, item },
        );
    }

    /// `-[QLPreviewPanelDelegate previewPanel:transitionImageForPreviewItem:contentRect:]`
    pub fn previewPanelTransitionImageForPreviewItemContentRect(
        self: Self,
        panel: ?PreviewPanel,
        item: ?PreviewItem,
        content_rect: ?*cg.Rect,
    ) ?objc.Object {
        return self.object.msgSend(
            ?objc.Object,
            "previewPanel:transitionImageForPreviewItem:contentRect:",
            .{ panel, item, content_rect },
        );
    }

    /// Each method's signature, for `objc.Subclass` to check overrides against.
    pub const signatures = struct {
        pub const @"-previewPanel:handleEvent:" = fn (?PreviewPanel, ?app_kit.Event) bool;
        pub const @"-previewPanel:sourceFrameOnScreenForPreviewItem:" = fn (
            ?PreviewPanel,
            ?PreviewItem,
        ) cg.Rect;
        pub const @"-previewPanel:transitionImageForPreviewItem:contentRect:" = fn (
            ?PreviewPanel,
            ?PreviewItem,
            ?*cg.Rect,
        ) ?objc.Object;
    };
};

/// An object conforming to `QLPreviewItem`.
/// As an `objc.Subclass` protocol, each method the class implements is
/// checked against it.
pub const PreviewItem = extern struct {
    object: objc.Object,

    const Self = @This();
    pub const Super = objc.Object;
    pub const protocol_name = "QLPreviewItem";

    /// An object that came from elsewhere, taken to conform to `QLPreviewItem`.
    pub fn from(object: objc.Object) Self {
        return .{ .object = object };
    }

    /// This object as a parent protocol's wrapper, or `objc.Object`.
    pub fn into(self: Self, comptime T: type) T {
        if (!comptime inherits(Self, T)) {
            @compileError(protocol_name ++ " does not inherit from " ++ @typeName(T));
        }
        return objc.abi.wrap(T, self.object);
    }

    pub fn retain(self: Self) Self {
        return .{ .object = self.object.retain() };
    }

    pub fn release(self: Self) void {
        self.object.release();
    }

    pub fn autorelease(self: Self) Self {
        return .{ .object = self.object.autorelease() };
    }

    /// `-[QLPreviewItem previewItemURL]`
    pub fn previewItemURL(self: Self) ?foundation.Url {
        return self.object.msgSend(?foundation.Url, "previewItemURL", .{});
    }

    /// `-[QLPreviewItem previewItemTitle]`
    pub fn previewItemTitle(self: Self) ?foundation.String {
        return self.object.msgSend(?foundation.String, "previewItemTitle", .{});
    }

    /// `-[QLPreviewItem previewItemDisplayState]`
    pub fn previewItemDisplayState(self: Self) ?objc.Object {
        return self.object.msgSend(?objc.Object, "previewItemDisplayState", .{});
    }

    /// Each method's signature, for `objc.Subclass` to check overrides against.
    pub const signatures = struct {
        pub const @"-previewItemURL" = fn () ?foundation.Url;
        pub const @"-previewItemTitle" = fn () ?foundation.String;
        pub const @"-previewItemDisplayState" = fn () ?objc.Object;
    };
};
