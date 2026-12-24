//! Keyboard layouts: which character a key types, from its key code and the
//! modifiers, without an event -- reached as `mac.keyboard`, under
//! `-Dkeyboard`.
//!
//! ```zig
//! const layout = try mac.keyboard.Layout.initCurrent() orelse return;
//! defer layout.deinit();
//!
//! const key = try layout.translate(event.keyCode(), .{ .command = true }) orelse return;
//! if (key.character() == '^') zoomIn(); // Also on a French keyboard, where ^ is a dead key.
//! ```
//!
//! ## Dead keys
//!
//! A dead key types nothing by itself: it waits, and changes the letter
//! after it. Its key event has no text, so a shortcut cannot be found from
//! that. `Key.is_dead` says that a key is one, and `Key.units` is its own
//! character, such as the ^ that it would type before a space.
//!
//! ## When the user switches
//!
//! A `Layout` stays what it was. Ask `isCurrent` when a key is pressed, and
//! make another with `initCurrent` once it says no: asking costs less than a
//! microsecond.
//!
//! ## Threads
//!
//! Everything here is for the main thread. TextInputSources.h says that an
//! app with a user interface must call it there, and Events.h that asking for
//! the keyboard's type is not thread safe.
//!
//! Zig's C translator is not given Carbon's headers, so the few functions
//! used here are declared by hand at the bottom of this file.

const std = @import("std");
const raw = @import("mac_raw");
const cast = @import("../cast.zig");
const cf = @import("../cf.zig");
const dispatch = @import("../dispatch/dispatch.zig");
const errors = @import("../errors.zig");

const Error = errors.Error;

/// True when the package was built with `-Dkeyboard` (the default).
pub const enabled = true;

/// The keys held down with another. Left and right are the same here.
pub const Modifiers = packed struct(u8) {
    // The bits of Events.h, shifted as `UCKeyTranslate` takes them.
    command: bool = false,
    shift: bool = false,
    caps_lock: bool = false,
    option: bool = false,
    control: bool = false,
    _5: u3 = 0,
};

/// The most UTF-16 units that a key can give here. UnicodeUtilities.h says that more than 4 are
/// rare, and no layout of macOS 27 has more.
pub const units_max = 16;

/// What a key gives.
pub const Key = struct {
    /// Whether it waits for the next key, and changes that. A few such keys, in the layouts for
    /// Tibetan, type something at once too.
    is_dead: bool,
    buffer: [units_max]u16,
    unit_count: u8,

    /// The text it types, or a dead key's own character, in UTF-16. It is empty only for a dead
    /// key that has none, such as a digit in Unicode Hex Input. Return, Escape, the arrows and the
    /// function keys give control characters.
    pub fn units(self: *const Key) []const u16 {
        std.debug.assert(self.unit_count <= units_max);
        std.debug.assert(self.is_dead or self.unit_count > 0);
        return self.buffer[0..self.unit_count];
    }

    /// The same if it is one Unicode character, and null if it is none or several.
    pub fn character(self: *const Key) ?u21 {
        const text = self.units();
        if (text.len == 0) return null;
        const has_pair = std.unicode.utf16IsHighSurrogate(text[0]);
        std.debug.assert(units_max >= 2);
        if (!has_pair) return if (text.len == 1) text[0] else null;
        if (text.len != 2) return null;
        // Half of a pair is no character.
        return std.unicode.utf16DecodeSurrogatePair(text) catch null;
    }
};

/// A keyboard layout, such as US or French.
pub const Layout = struct {
    source: *InputSource,
    /// The source owns it.
    data: cf.Data,

    /// The layout that the user has selected, or the one that their input method uses. null if it
    /// has no Unicode data to look keys up in. Yours to `deinit`.
    pub fn initCurrent() Error!?Layout {
        std.debug.assert(dispatch.isMainThread());
        const source = try errors.checkPtr(TISCopyCurrentKeyboardLayoutInputSource());
        return take(source);
    }

    /// The layout with an identifier, such as `"com.apple.keylayout.French"`, whether or not the
    /// user has it in their list. null if there is none, or it has no Unicode data. It is not
    /// selected. Yours to `deinit`.
    pub fn init(identifier: []const u8) Error!?Layout {
        std.debug.assert(dispatch.isMainThread());
        const name = try cf.String.init(identifier);
        defer name.deinit();
        const filter = try cf.Dictionary.initFixed(.{.{
            .key = cf.Type{ .handle = kTISPropertyInputSourceID.? },
            .value = name.asType(),
        }});
        defer filter.deinit();
        // TextInputSources.h says to look among all that are installed only after the user's own.
        for ([_]u8{ 0, 1 }) |includes_all| {
            const found = cf.Array.fromRaw(
                TISCreateInputSourceList(filter.toRaw(), includes_all),
            ) orelse continue;
            defer found.deinit();
            const first = found.at(0) orelse continue;
            return take(CFRetain(first.handle));
        }
        return null;
    }

    /// Takes over a reference to `source`, and lets it go if it has no data.
    fn take(source: *InputSource) ?Layout {
        std.debug.assert(raw.CFGetTypeID(source) == TISInputSourceGetTypeID());
        const property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData);
        const found = cf.Data.fromRaw(property) orelse {
            raw.CFRelease(source);
            return null;
        };
        std.debug.assert(found.bytes().len > 0);
        return .{ .source = source, .data = found };
    }

    pub fn deinit(self: Layout) void {
        std.debug.assert(dispatch.isMainThread());
        raw.CFRelease(self.source);
    }

    /// Whether the user still has this layout selected.
    pub fn isCurrent(self: Layout) bool {
        std.debug.assert(dispatch.isMainThread());
        const current = TISCopyCurrentKeyboardLayoutInputSource() orelse return false;
        defer raw.CFRelease(current);
        return raw.CFEqual(self.source, current) != 0;
    }

    /// What the key `code`, as in `Event.keyCode`, gives with `modifiers`, on the keyboard that
    /// was used last. null for a key that gives nothing. No dead key before it has a part in this.
    pub fn translate(self: Layout, code: u16, modifiers: Modifiers) Error!?Key {
        std.debug.assert(dispatch.isMainThread());
        const typed = try self.look(code, modifiers, .{ .has_dead_keys = true });
        if (!typed.is_dead) return if (typed.unit_count > 0) typed else null;
        var own = try self.look(code, modifiers, .{ .has_dead_keys = false });
        std.debug.assert(!own.is_dead);
        own.is_dead = true;
        return own;
    }

    fn look(
        self: Layout,
        code: u16,
        modifiers: Modifiers,
        options: struct { has_dead_keys: bool },
    ) Error!Key {
        std.debug.assert(modifiers._5 == 0); // Bits that Events.h gives another meaning.
        const key_action_down = 0;
        const no_dead_keys_mask: u32 = 1;
        var state: u32 = 0;
        var count: c_ulong = 0;
        var key: Key = .{ .is_dead = false, .buffer = @splat(0), .unit_count = 0 };
        const status = UCKeyTranslate(
            self.data.bytes().ptr,
            code,
            key_action_down,
            @as(u8, @bitCast(modifiers)),
            LMGetKbdType(),
            if (options.has_dead_keys) 0 else no_dead_keys_mask,
            &state,
            key.buffer.len,
            &count,
            &key.buffer,
        );
        // Damaged data, or more units than there is room for.
        if (status != 0 or count > units_max) return Error.Failed;
        key.unit_count = @intCast(count);
        key.is_dead = options.has_dead_keys and state != 0;
        return key;
    }
};

// ---------------------------------------------------------------------
// The declarations this uses, from HIToolbox's TextInputSources.h and
// Events.h, which are part of Carbon, and from CarbonCore's
// UnicodeUtilities.h.
// ---------------------------------------------------------------------

pub const InputSource = opaque {};
extern fn TISInputSourceGetTypeID() raw.CFTypeID;
extern fn TISCopyCurrentKeyboardLayoutInputSource() ?*InputSource;
extern fn TISCreateInputSourceList(
    properties: raw.CFDictionaryRef,
    includes_all: u8,
) raw.CFArrayRef;
/// Declared as `void *`: what it is depends on the key. It is asked only for the layout's data,
/// which TextInputSources.h says is a CFData.
extern fn TISGetInputSourceProperty(source: *InputSource, key: raw.CFStringRef) raw.CFDataRef;
/// `CFRetain`, for an item of `TISCreateInputSourceList`, which are all input sources.
extern fn CFRetain(source: *const anyopaque) *InputSource;
extern const kTISPropertyInputSourceID: raw.CFStringRef;
extern const kTISPropertyUnicodeKeyLayoutData: raw.CFStringRef;

extern fn LMGetKbdType() u8;
extern fn UCKeyTranslate(
    layout: *const anyopaque,
    code: u16,
    action: u16,
    modifiers: u32,
    keyboard_type: u32,
    options: u32,
    dead_key_state: *u32,
    units_max: c_ulong,
    unit_count: *c_ulong,
    units: [*]u16,
) i32;

test {
    _ = @import("tests.zig");
}
