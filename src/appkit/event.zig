//! Events made by hand, to give to `window.sendEvent` or a view, as a test does -- reached as
//! `appkit.event`. No real input is involved, so the user's own mouse and keyboard are left alone.
//!
//! ```zig
//! const click = appkit.event.mouse(.{ .type = .left_mouse_down, .location = .init(30, 40) }).?;
//! const escape = appkit.event.key(.{ .type = .key_down, .key_code = 53 }).?;
//! const left = appkit.event.enterExit(.{ .type = .mouse_exited }).?;
//! ```
//!
//! These are NSEvent's own factories, whose selectors are over 100 characters long, with options
//! in place of their arguments. Each answers null when AppKit will not make the event. What it
//! makes is autoreleased.

const std = @import("std");
const objc = @import("../objc/objc.zig");
const foundation = @import("../foundation/foundation.zig");
const cg = @import("../cg/cg.zig");
const generated = @import("generated.zig");

const Event = generated.Event;

/// AppKit has no use for a graphics context here any more, and asks for nil.
const no_context: ?generated.GraphicsContext = null;

pub const Mouse = struct {
    /// A button going down or up, or the mouse moving or being dragged.
    type: generated.EventType,
    /// In the window's points, which go up from its bottom left corner.
    location: cg.Point = .zero,
    modifiers: generated.EventModifierFlags = .{},
    /// Seconds since the system started.
    timestamp: f64 = 0,
    /// `window.windowNumber()`, or 0 for none.
    window_number: objc.Integer = 0,
    event_number: objc.Integer = 0,
    click_count: objc.Integer = 1,
    /// From 0 to 1.
    pressure: f32 = 1,
};

/// A press, a release, a move or a drag: `+[NSEvent mouseEventWithType:...]`.
pub fn mouse(options: Mouse) ?Event {
    std.debug.assert(switch (options.type) {
        .left_mouse_down, .left_mouse_up, .left_mouse_dragged => true,
        .right_mouse_down, .right_mouse_up, .right_mouse_dragged => true,
        .other_mouse_down, .other_mouse_up, .other_mouse_dragged => true,
        .mouse_moved => true,
        else => false, // AppKit raises an exception, which would end the program.
    });
    std.debug.assert(options.click_count >= 0);
    return Event.class().msgSend(?Event, "mouseEventWithType:location:modifierFlags:timestamp:" ++
        "windowNumber:context:eventNumber:clickCount:pressure:", .{
        options.type,
        options.location,
        options.modifiers,
        options.timestamp,
        options.window_number,
        no_context,
        options.event_number,
        options.click_count,
        options.pressure,
    });
}

pub const Key = struct {
    /// `.key_down`, `.key_up`, or `.flags_changed` for a modifier.
    type: generated.EventType,
    /// Which key, whatever the keyboard's layout says it types: 53 is escape.
    key_code: c_ushort,
    /// What it types. null is nothing.
    characters: ?foundation.String = null,
    /// What it would type without the modifiers, shift aside. null is the same as `characters`.
    characters_ignoring_modifiers: ?foundation.String = null,
    modifiers: generated.EventModifierFlags = .{},
    /// Whether it comes from the key being held down.
    is_repeat: bool = false,
    location: cg.Point = .zero,
    /// Seconds since the system started.
    timestamp: f64 = 0,
    /// `window.windowNumber()`, or 0 for none.
    window_number: objc.Integer = 0,
};

/// A key going down or up, or a modifier changing: `+[NSEvent keyEventWithType:...]`.
pub fn key(options: Key) ?Event {
    std.debug.assert(switch (options.type) {
        .key_down, .key_up, .flags_changed => true,
        else => false, // AppKit raises an exception, which would end the program.
    });
    // Only a key that goes down repeats.
    std.debug.assert(!options.is_repeat or options.type == .key_down);
    const characters = options.characters orelse foundation.String.literal("");
    return Event.class().msgSend(?Event, "keyEventWithType:location:modifierFlags:timestamp:" ++
        "windowNumber:context:characters:charactersIgnoringModifiers:isARepeat:keyCode:", .{
        options.type,
        options.location,
        options.modifiers,
        options.timestamp,
        options.window_number,
        no_context,
        characters,
        options.characters_ignoring_modifiers orelse characters,
        options.is_repeat,
        options.key_code,
    });
}

pub const EnterExit = struct {
    /// `.mouse_entered`, `.mouse_exited` or `.cursor_update`.
    type: generated.EventType,
    /// In the window's points, which go up from its bottom left corner.
    location: cg.Point = .zero,
    modifiers: generated.EventModifierFlags = .{},
    /// Seconds since the system started.
    timestamp: f64 = 0,
    /// `window.windowNumber()`, or 0 for none.
    window_number: objc.Integer = 0,
    event_number: objc.Integer = 0,
    /// Which tracking area, as `addTrackingRect` numbers them.
    tracking_number: objc.Integer = 0,
};

/// The mouse coming into a tracking area or leaving it:
/// `+[NSEvent enterExitEventWithType:...]`. It carries no user data.
pub fn enterExit(options: EnterExit) ?Event {
    std.debug.assert(switch (options.type) {
        .mouse_entered, .mouse_exited, .cursor_update => true,
        else => false, // AppKit raises an exception, which would end the program.
    });
    std.debug.assert(options.tracking_number >= 0);
    // A `void *` to AppKit, for which a null object will do. The generated method takes a real one.
    const no_data: ?objc.Object = null;
    return Event.class().msgSend(?Event, "enterExitEventWithType:location:modifierFlags:" ++
        "timestamp:windowNumber:context:eventNumber:trackingNumber:userData:", .{
        options.type,
        options.location,
        options.modifiers,
        options.timestamp,
        options.window_number,
        no_context,
        options.event_number,
        options.tracking_number,
        no_data,
    });
}
