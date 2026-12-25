//! Drawing a string, under `-Dcoretext` (on by default).
//!
//! CoreGraphics cannot lay text out. It can draw *glyphs* -- numbered
//! outlines at positions you work out yourself -- and the calls that took
//! a string (`CGContextShowText`, `CGContextSelectFont`) were deprecated in
//! macOS 10.9 and never handled anything beyond Latin-1. Turning characters
//! into positioned glyphs is CoreText's job.
//!
//! This is a bridge, not a CoreText binding. It covers one line of text --
//! enough to label a chart, stamp a caption or measure a string -- and the
//! glyphs of a line in several fonts, for a renderer that keeps its own
//! pictures of them. `Typesetter` makes the rows of a text, once you know
//! where each ends. It stops short of paragraphs and of choosing those
//! ends. For that, use CoreText directly; the handles here convert with
//! `toRaw`.
//!
//! CoreText's own headers cannot be run through Zig's C translator (they
//! are full of blocks), so the handful of functions used here are declared
//! by hand at the bottom of this file rather than coming from `cg.raw`.
//!
//! ## Text in a flipped context
//!
//! Glyphs are positioned by the *text matrix*, which is separate from the
//! CTM. In a context that has been flipped with `flipVertically`, the CTM
//! turns glyphs upside down and the text matrix has to turn them back:
//!
//! ```zig
//! ctx.flipVertically(height);
//! ctx.setTextMatrix(.scaling(1, -1));   // or text draws mirrored
//! try cg.text.draw(ctx, "hello", font, .init(20, 40), null);
//! ```
//!
//! In an unflipped context the text matrix should be the identity, which is
//! what a fresh context already has.
//!
//! R5 exception: a function MAY have no assertion, because most of them only convert their
//! arguments and call Apple's API. What comes back is outside data, so it MUST be handled as
//! an error or a null, not asserted. A function with a contract of its own MUST assert it.

const std = @import("std");
const raw = @import("mac_raw");
const errors = @import("../errors.zig");
const cf = @import("../cf.zig");
const cast = @import("../cast.zig");
const blocks = @import("../objc/block.zig");
const geometry = @import("geometry.zig");
const color_mod = @import("color.zig");
const context_mod = @import("context.zig");
const path_mod = @import("path.zig");

const Error = errors.Error;
const CopyError = errors.CopyError;
const Float = geometry.Float;
const Point = geometry.Point;
const Rect = geometry.Rect;
const Color = color_mod.Color;
const Context = context_mod.Context;
const Path = path_mod.Path;

/// True when the package was built with `-Dcoretext` (the default).
pub const enabled = true;

/// Which of a font's glyphs: a number that means something only in that font. Zero is the box
/// drawn for a character the font lacks. `Glyph` is another thing: a glyph laid out, with its
/// outline.
pub const GlyphId = raw.CGGlyph;

/// A place in a line's text, counted in UTF-16 units.
pub const Index = raw.CFIndex;

/// A font at a size. Reference counted; make one and keep it rather than
/// creating one per string.
pub const Font = struct {
    handle: *CTFont,

    /// A font by PostScript or full name -- `"Helvetica"`,
    /// `"SFMono-Regular"`. CoreText substitutes something else rather than
    /// failing when the name is unknown, so a typo produces the wrong font
    /// and not an error.
    pub fn init(name: []const u8, points: Float) Error!Font {
        const cf_name = try cf.String.init(name);
        defer cf_name.deinit();
        const created = CTFontCreateWithName(cf_name.toRaw(), points, null);
        return .{ .handle = try errors.checkPtr(created) };
    }

    /// What to look for when choosing a font by what it looks like.
    pub const Choice = struct {
        /// Such as `"Helvetica Neue"`. null is the system UI font.
        family: ?[]const u8 = null,
        points: Float,
        /// From -1 to 1: 0 is regular, and 0.4 is bold.
        weight: Float = 0,
        italic: bool = false,
    };

    /// The nearest font there is to `choice`. Like `init`, it substitutes
    /// another family rather than failing when there is none of that name.
    pub fn initChoice(choice: Choice) Error!Font {
        std.debug.assert(choice.weight >= -1);
        std.debug.assert(choice.weight <= 1);
        const weight = try cf.Number.initFloat(choice.weight);
        defer weight.deinit();
        const slant = try cf.Number.initFloat(if (choice.italic) italic_slant else 0);
        defer slant.deinit();
        const traits = try cf.Dictionary.initFixed(.{
            .{ .key = cf.Type{ .handle = kCTFontWeightTrait.? }, .value = weight.asType() },
            .{ .key = cf.Type{ .handle = kCTFontSlantTrait.? }, .value = slant.asType() },
        });
        defer traits.deinit();

        const family = choice.family orelse {
            // The system's font has no public family name, so start from it and change its traits.
            const system = try initSystem(choice.points);
            defer system.deinit();
            const wanted = try createDescriptor(traits, null);
            defer raw.CFRelease(wanted);
            const created = CTFontCreateCopyWithAttributes(
                system.handle,
                choice.points,
                null,
                wanted,
            );
            return .{ .handle = try errors.checkPtr(created) };
        };
        const name = try cf.String.init(family);
        defer name.deinit();
        const wanted = try createDescriptor(traits, name);
        defer raw.CFRelease(wanted);
        const created = CTFontCreateWithFontDescriptor(wanted, choice.points, null);
        return .{ .handle = try errors.checkPtr(created) };
    }

    /// The font of one face from a family's `Faces`.
    pub fn initFace(face: Face, points: Float) Error!Font {
        std.debug.assert(points > 0); // CoreText would take 0 to mean its own default.
        const created = CTFontCreateWithFontDescriptor(face.descriptor.handle, points, null);
        return .{ .handle = try errors.checkPtr(created) };
    }

    /// The system UI font, which is what matches the rest of the platform.
    pub fn initSystem(points: Float) Error!Font {
        return .{
            .handle = try errors.checkPtr(
                CTFontCreateUIFontForLanguage(ui_font_system, points, null),
            ),
        };
    }

    /// The system's fixed-pitch font, for anything in columns.
    pub fn initMonospaced(points: Float) Error!Font {
        return .{
            .handle = try errors.checkPtr(
                CTFontCreateUIFontForLanguage(ui_font_user_fixed_pitch, points, null),
            ),
        };
    }

    /// The same font at another size, which is yours to `deinit`.
    pub fn withSize(self: Font, points: Float) Error!Font {
        std.debug.assert(points > 0); // CoreText would take 0 to mean its own default.
        const created = CTFontCreateCopyWithAttributes(self.handle, points, null, null);
        return .{ .handle = try errors.checkPtr(created) };
    }

    /// Something that an OpenType font can do in more than one way.
    pub const Feature = struct {
        /// Such as "liga" for ligatures, "tnum" for digits of one width, "ss01" for the first of
        /// its other styles, and "zero" for a zero with a slash.
        tag: *const [4]u8,
        /// 0 is off and 1 is on. Some take a higher number, to choose one of several shapes.
        value: u32 = 1,
    };

    /// The same font with these turned on or off, on top of what this one has, which is yours to
    /// `deinit`. A tag that the font does not know changes nothing: CoreText does not say so, but
    /// the result is then `eql` to this font. Ask once and keep the font, as with `init`.
    pub fn withFeatures(self: Font, features: []const Feature) Error!Font {
        const list = try errors.checkPtr(
            raw.CFArrayCreateMutable(null, 0, &raw.kCFTypeArrayCallBacks),
        );
        defer raw.CFRelease(list);
        for (features) |feature| {
            const setting = try createFeature(feature);
            defer setting.deinit();
            raw.CFArrayAppendValue(list, setting.handle);
        }
        const attributes = try cf.Dictionary.initFixed(.{.{
            .key = cf.Type{ .handle = kCTFontFeatureSettingsAttribute.? },
            .value = cf.Type{ .handle = list },
        }});
        defer attributes.deinit();
        const wanted = try errors.checkPtr(
            CTFontDescriptorCreateWithAttributes(attributes.toRaw()),
        );
        defer raw.CFRelease(wanted);
        const same_size = 0;
        const created = CTFontCreateCopyWithAttributes(self.handle, same_size, null, wanted);
        return .{ .handle = try errors.checkPtr(created) };
    }

    pub fn deinit(self: Font) void {
        raw.CFRelease(self.handle);
    }

    pub fn retain(self: Font) Font {
        return .{ .handle = cast.retain(self.handle) };
    }

    /// How many references there are, only for a test that looks for leaks:
    /// compare the counts before and after. The system holds references of
    /// its own, so one count alone says nothing.
    pub fn retainCount(self: Font) usize {
        return cast.retainCount(self.handle);
    }

    pub inline fn toRaw(self: Font) *CTFont {
        return self.handle;
    }

    pub fn size(self: Font) Float {
        return CTFontGetSize(self.handle);
    }

    /// How far glyphs reach above the baseline.
    pub fn ascent(self: Font) Float {
        return CTFontGetAscent(self.handle);
    }

    /// How far glyphs reach below the baseline, as a positive number.
    pub fn descent(self: Font) Float {
        return CTFontGetDescent(self.handle);
    }

    /// The extra space the font asks for between lines, which is usually 0.
    pub fn leading(self: Font) Float {
        return CTFontGetLeading(self.handle);
    }

    /// Baseline to baseline: what to step by when stacking lines.
    pub fn lineHeight(self: Font) Float {
        return self.ascent() + self.descent() + self.leading();
    }

    /// Whether two handles are the same font, at the same size. CoreText
    /// gives out several handles to one font.
    pub fn eql(self: Font, other: Font) bool {
        return raw.CFEqual(self.handle, other.handle) != 0;
    }

    /// The same for fonts that are `eql`, to look one up in a table.
    pub fn hash(self: Font) usize {
        return raw.CFHash(self.handle);
    }

    /// Whether the font's glyphs are pictures in their own colours, as
    /// emoji are, rather than shapes to fill.
    pub fn hasColorGlyphs(self: Font) bool {
        return CTFontGetSymbolicTraits(self.handle) & trait_color_glyphs != 0;
    }

    /// The glyph for one character, or null if the font has none.
    pub fn glyphFor(self: Font, character: u21) ?GlyphId {
        var units: [2]u16 = undefined;
        var count: raw.CFIndex = 1;
        if (character < 0x10000) {
            units[0] = @intCast(character);
        } else {
            const above = character - 0x10000;
            units[0] = @intCast(0xd800 + (above >> 10)); // The high surrogate.
            units[1] = @intCast(0xdc00 + (above & 0x3ff));
            count = 2;
        }
        var found: [2]GlyphId = .{ 0, 0 };
        if (!CTFontGetGlyphsForCharacters(self.handle, &units, &found, count)) return null;
        return found[0];
    }

    /// What a glyph covers around its origin, with y up. Pixels at the edge
    /// can reach a little further.
    pub fn glyphBounds(self: Font, glyph: GlyphId) Rect {
        const glyph_list = [1]GlyphId{glyph};
        return .fromRaw(CTFontGetBoundingRectsForGlyphs(self.handle, 0, &glyph_list, null, 1));
    }

    /// Draws one glyph with its origin at `origin`, in the fill colour
    /// unless the font has its own.
    pub fn drawGlyph(self: Font, ctx: Context, glyph: GlyphId, origin: Point) void {
        const glyph_list = [1]GlyphId{glyph};
        const positions = [1]raw.CGPoint{origin.toRaw()};
        CTFontDrawGlyphs(self.handle, &glyph_list, &positions, 1, ctx.toRaw());
    }

    /// Draws each glyph with its origin at the position of the same index, as `drawGlyph` draws
    /// one. For many glyphs of a font this takes about 40% less time than a call for each.
    pub fn drawGlyphs(
        self: Font,
        ctx: Context,
        glyph_list: []const GlyphId,
        origins: []const Point,
    ) void {
        std.debug.assert(glyph_list.len == origins.len);
        if (glyph_list.len == 0) return;
        // R9 exception: this MAY cast, because `Point` is laid out as a CGPoint, which
        // `geometry.zig` asserts. There MUST be one for each glyph, as asserted above.
        const positions: [*]const raw.CGPoint = @ptrCast(origins.ptr);
        CTFontDrawGlyphs(self.handle, glyph_list.ptr, positions, glyph_list.len, ctx.toRaw());
    }

    /// The font's full name, in memory the caller owns. Worth checking
    /// after `init`, since an unknown name substitutes silently.
    // R3 exception: this MAY allocate outside setup, because the length is known only once the
    // string exists. It MUST use only the allocator it is given, and free on every failure.
    pub fn fullName(self: Font, allocator: std.mem.Allocator) CopyError![]u8 {
        const name = cf.String.fromRaw(CTFontCopyFullName(self.handle)) orelse
            return Error.Failed;
        defer name.deinit();
        return name.toOwnedSlice(allocator);
    }
};

/// A feature as CoreText takes it. The caller releases it.
fn createFeature(feature: Font.Feature) Error!cf.Dictionary {
    for (feature.tag) |letter| std.debug.assert(std.ascii.isPrint(letter)); // As OpenType says.
    const tag = try cf.String.init(feature.tag);
    defer tag.deinit();
    const value = try cf.Number.initInt(feature.value);
    defer value.deinit();
    return cf.Dictionary.initFixed(.{
        .{ .key = cf.Type{ .handle = kCTFontOpenTypeFeatureTag.? }, .value = tag.asType() },
        .{ .key = cf.Type{ .handle = kCTFontOpenTypeFeatureValue.? }, .value = value.asType() },
    });
}

/// One face of a family, at no size yet: what `Font.initFace` makes a font from. It belongs to the
/// `Faces` that it came from.
pub const Face = struct {
    /// A `CTFontDescriptor`.
    descriptor: cf.Type,
    /// From -1 to 1, on CoreText's scale: 0 is regular, 0.23 is medium and 0.4 is bold.
    weight: Float,
    /// More than 0 for an italic, such as 0.07.
    slant: Float,
    /// Less than 0 for a condensed face, such as -0.2, and more for a wide one.
    width: Float,
};

/// Every face of a family, for choosing one by rules of your own.
/// `Font.initChoice` leaves the choice to CoreText, which gives the bold of a family that has no
/// medium.
pub const Faces = struct {
    array: cf.Array,

    /// null if there is no family of that name: no other is put in its place. Case does not
    /// matter. The system's own font has no public family name, so use `initChoice` for that.
    pub fn init(family: []const u8) Error!?Faces {
        const name = try cf.String.init(family);
        defer name.deinit();
        const family_key: cf.Type = .{ .handle = kCTFontFamilyNameAttribute.? };
        const attributes = try cf.Dictionary.initFixed(.{
            .{ .key = family_key, .value = name.asType() },
        });
        defer attributes.deinit();
        const wanted = try errors.checkPtr(
            CTFontDescriptorCreateWithAttributes(attributes.toRaw()),
        );
        defer raw.CFRelease(wanted);
        // The family has to match, or CoreText may answer with another.
        var keys = [1]raw.CFTypeRef{family_key.handle};
        const required = try errors.checkPtr(
            raw.CFSetCreate(null, &keys, keys.len, &raw.kCFTypeSetCallBacks),
        );
        defer raw.CFRelease(required);
        const found = cf.Array.fromRaw(
            CTFontDescriptorCreateMatchingFontDescriptors(wanted, required),
        ) orelse return null;
        if (found.count() > 0) return .{ .array = found };
        found.deinit();
        return null;
    }

    /// The fonts in the contents of a font file, such as one that is part of the program. Only
    /// these faces lead to them: they are not found by name, by `Font.init` or anything else.
    /// null if there is no font in it.
    pub fn initData(data: cf.Data) Error!?Faces {
        const found = cf.Array.fromRaw(
            CTFontManagerCreateFontDescriptorsFromData(data.toRaw()),
        ) orelse return null;
        if (found.count() > 0) return .{ .array = found };
        found.deinit();
        return null;
    }

    pub fn deinit(self: Faces) void {
        self.array.deinit();
    }

    /// At least 1.
    pub fn count(self: Faces) usize {
        return self.array.count();
    }

    pub fn at(self: Faces, index: usize) Face {
        std.debug.assert(index < self.count());
        const descriptor = self.array.at(index).?; // Within the count.
        var face: Face = .{ .descriptor = descriptor, .weight = 0, .slant = 0, .width = 0 };
        const copied = cf.Type.fromRaw(
            CTFontDescriptorCopyAttribute(descriptor.handle, kCTFontTraitsAttribute),
        ) orelse return face;
        defer copied.deinit();
        // A trait that is not there is that of a regular face.
        const traits = copied.as(cf.Dictionary) orelse return face;
        face.weight = traits.getFloat(kCTFontWeightTrait) orelse 0;
        face.slant = traits.getFloat(kCTFontSlantTrait) orelse 0;
        face.width = traits.getFloat(kCTFontWidthTrait) orelse 0;
        return face;
    }
};

/// Why the fonts of a file could not be registered, or taken away again.
pub const RegisterError = Error || error{
    FileNotFound,
    AccessDenied,
    /// It is not a font file, or it is damaged.
    NotFontFile,
    AlreadyRegistered,
    NotRegistered,
    InUse,
    /// There is another font of that name.
    DuplicateName,
};

/// Lets this process find the fonts in a file by name and family, as if they were installed: a
/// `.ttf`, `.otf` or `.ttc`. It lasts until `unregisterFonts` or the end of the process, and no
/// other program sees it. Leave the file where it is meanwhile.
pub fn registerFonts(path: []const u8) RegisterError!void {
    return changeFonts(path, CTFontManagerRegisterFontsForURL);
}

/// Takes back `registerFonts` for the same file.
pub fn unregisterFonts(path: []const u8) RegisterError!void {
    return changeFonts(path, CTFontManagerUnregisterFontsForURL);
}

fn changeFonts(
    path: []const u8,
    comptime change: fn (raw.CFURLRef, u32, *raw.CFErrorRef) callconv(.c) bool,
) RegisterError!void {
    std.debug.assert(path.len > 0);
    const url = try cf.Url.initFilePath(path);
    defer url.deinit();
    const scope_process = 1; // The others change the user's Mac.
    var details: raw.CFErrorRef = null;
    const is_done = change(url.toRaw(), scope_process, &details);
    defer if (details) |given| raw.CFRelease(given);
    if (is_done) return;
    return registerErrorOf(if (details) |given| raw.CFErrorGetCode(given) else 0);
}

/// The codes of CTFontManagerErrors.h.
fn registerErrorOf(code: raw.CFIndex) RegisterError {
    return switch (code) {
        101 => error.FileNotFound,
        102 => error.AccessDenied,
        103, 104 => error.NotFontFile,
        105 => error.AlreadyRegistered,
        201 => error.NotRegistered,
        202 => error.InUse,
        305 => error.DuplicateName,
        else => error.Failed,
    };
}

/// The slant that finds a family's italic, on CoreText's scale from -1 to 1.
const italic_slant: Float = 0.07;

/// What to look for. The caller releases it.
fn createDescriptor(traits: cf.Dictionary, family: ?cf.String) Error!*CTFontDescriptor {
    const traits_key = cf.Type{ .handle = kCTFontTraitsAttribute.? };
    const attributes = if (family) |name|
        try cf.Dictionary.initFixed(.{
            .{ .key = traits_key, .value = traits.asType() },
            .{
                .key = cf.Type{ .handle = kCTFontFamilyNameAttribute.? },
                .value = name.asType(),
            },
        })
    else
        try cf.Dictionary.initFixed(.{.{ .key = traits_key, .value = traits.asType() }});
    defer attributes.deinit();
    return errors.checkPtr(CTFontDescriptorCreateWithAttributes(attributes.toRaw()));
}

/// One laid-out line of text. Laying out costs something, so a label drawn
/// every frame is worth keeping rather than rebuilding.
pub const Line = struct {
    handle: *CTLine,

    /// Lays `text` out in `font`.
    ///
    /// `color` null means the line takes the context's fill colour when it
    /// is drawn, so `ctx.setFillColor(...)` works the way it does for
    /// everything else. Give a `Color` to bind the colour to the line
    /// instead.
    ///
    /// Newlines are not line breaks here -- this is one line, and CoreText
    /// lays the whole string out along it. Split the text first.
    pub fn init(text: []const u8, font: Font, color: ?Color) Error!Line {
        const string = try cf.String.init(text);
        defer string.deinit();

        const font_key = cf.Type{ .handle = kCTFontAttributeName.? };
        const font_value = cf.Type{ .handle = font.handle };

        const attributes = if (color) |c|
            try cf.Dictionary.initFixed(.{
                .{ .key = font_key, .value = font_value },
                .{
                    .key = cf.Type{ .handle = kCTForegroundColorAttributeName.? },
                    .value = cf.Type{ .handle = c.toRaw().? },
                },
            })
        else
            try cf.Dictionary.initFixed(.{
                .{ .key = font_key, .value = font_value },
                .{
                    .key = cf.Type{ .handle = kCTForegroundColorFromContextAttributeName.? },
                    .value = cf.Boolean.of(true).asType(),
                },
            });
        defer attributes.deinit();

        const attributed = raw.CFAttributedStringCreate(
            null,
            string.toRaw(),
            attributes.toRaw(),
        );
        const checked = try errors.checkPtr(attributed);
        defer raw.CFRelease(checked);

        return .{ .handle = try errors.checkPtr(CTLineCreateWithAttributedString(checked)) };
    }

    /// Part of a line in one font.
    pub const Span = struct {
        text: []const u8,
        font: Font,
        /// null is the context's fill colour, as in `init`. Either every
        /// span has a colour or none has: CoreText leaves the colour of one
        /// behind for the next, which would otherwise take it.
        color: ?Color = null,
        /// Such as `"ja"`, `"ko"` or `"zh-Hant"`, for characters that several languages share and
        /// each draws in its own way. null leaves it to the languages that the user has chosen.
        language: ?[]const u8 = null,
    };

    /// How to lay out a line, beside what is in it.
    pub const Layout = struct {
        /// Tabs go to the next multiple of this, in points. null is where
        /// CoreText puts them by itself.
        tab_interval: ?Float = null,
    };

    /// Lays out the texts of `spans`, joined in order, as one line. Spans
    /// in the same font and colour are shaped together, so that letters
    /// join and kern across them.
    pub fn initSpans(spans: []const Span) Error!Line {
        return initSpansWith(spans, .{});
    }

    /// `initSpans`, with tab stops of your own.
    pub fn initSpansWith(spans: []const Span, layout: Layout) Error!Line {
        const string = try createString(spans, layout);
        defer raw.CFRelease(string);
        return .{ .handle = try errors.checkPtr(CTLineCreateWithAttributedString(string)) };
    }

    /// The line's runs, from left to right. They belong to the line.
    pub fn runs(self: Line) RunIterator {
        return .{ .array = cf.Array.fromRaw(CTLineGetGlyphRuns(self.handle)) };
    }

    pub fn deinit(self: Line) void {
        raw.CFRelease(self.handle);
    }

    pub inline fn toRaw(self: Line) *CTLine {
        return self.handle;
    }

    pub fn glyphCount(self: Line) usize {
        const count = CTLineGetGlyphCount(self.handle);
        return if (count < 0) 0 else @intCast(count);
    }

    pub const Metrics = struct {
        /// How far the pen moves: the width to advance by, which is not the
        /// same as the width of the ink -- see `imageBounds`.
        width: Float,
        ascent: Float,
        descent: Float,
        leading: Float,

        pub fn height(self: Metrics) Float {
            return self.ascent + self.descent + self.leading;
        }
    };

    /// The typographic metrics: what to lay out against.
    pub fn metrics(self: Line) Metrics {
        var ascent: Float = 0;
        var descent: Float = 0;
        var leading: Float = 0;
        const width = CTLineGetTypographicBounds(self.handle, &ascent, &descent, &leading);
        return .{
            .width = width,
            .ascent = ascent,
            .descent = descent,
            .leading = leading,
        };
    }

    /// The rectangle the ink actually covers, relative to the baseline
    /// origin. Tighter than `metrics` -- use this to centre text or to size
    /// a box around it, and `metrics` to position the next line.
    pub fn imageBounds(self: Line, ctx: Context) Rect {
        return .fromRaw(CTLineGetImageBounds(self.handle, ctx.toRaw()));
    }

    /// Draws with the baseline starting at the context's current text
    /// position.
    pub fn draw(self: Line, ctx: Context) void {
        CTLineDraw(self.handle, ctx.toRaw());
    }

    /// Draws with the baseline starting at `origin`. Note that `origin` is
    /// on the **baseline**, not at the top of the text -- add
    /// `metrics().ascent` to place the top instead.
    pub fn drawAt(self: Line, ctx: Context, origin: Point) void {
        ctx.setTextPosition(origin);
        CTLineDraw(self.handle, ctx.toRaw());
    }

    /// Which part of a line goes when it is too long. It is a part of the text, so the end of
    /// Hebrew goes from the left.
    pub const Truncation = enum(u32) { start = 0, end = 1, middle = 2 };

    /// The line cut to at most `width`, with `token` where the rest was: a line of its own,
    /// usually an ellipsis, in the font and colour that it is to have. Without a token the text
    /// just stops. A line that fits is not cut. null if there is no room even for the token.
    ///
    /// The result is yours to `deinit`, cut or not. Ask the whole line, and not this one, for
    /// places in the text: CoreText gives the token one too, and does not say which text is gone.
    pub fn truncated(self: Line, width: Float, where: Truncation, token: ?Line) ?Line {
        std.debug.assert(width >= 0);
        std.debug.assert(std.math.isFinite(width));
        const token_handle = if (token) |given| given.handle else null;
        const cut = CTLineCreateTruncatedLine(self.handle, width, @backingInt(where), token_handle);
        return .{ .handle = cut orelse return null };
    }

    /// The place in the text nearest to `position`, which is measured from
    /// the line's origin: where what is typed after a click there goes. It
    /// counts UTF-16 units, as every `Index` does, not characters or bytes
    /// of UTF-8. A position over a character gives the place at its nearer
    /// edge, never one inside an emoji or between a letter and its accent.
    /// One beyond either end of the line gives the place at that end. null
    /// is a line without text, which has nothing to find.
    pub fn indexAt(self: Line, position: Point) ?Index {
        const index = CTLineGetStringIndexForPosition(self.handle, position.toRaw());
        return if (index == raw.kCFNotFound) null else index;
    }

    /// Where a place in the text is drawn, along the baseline from the
    /// line's origin. The two are the same except where left-to-right text
    /// meets right-to-left text: what is typed there goes to one side of the
    /// other text or the other, depending on which way it reads.
    pub const Offsets = struct {
        /// CoreText documents this as where a character that reads the way
        /// the line does would go. On macOS 27 it is that at one end of the
        /// text that reads the other way, and not at the other end, so a
        /// caret that has to be right is drawn at both offsets.
        primary: Float,
        secondary: Float,

        /// Whether the place is drawn in two, one at each offset.
        pub fn isSplit(self: Offsets) bool {
            return self.primary != self.secondary;
        }
    };

    /// Where to draw a caret at `index`, which counts UTF-16 units from the
    /// start of the text and is at most its length. An index inside an
    /// emoji, or between a letter and its accent, is drawn after the whole.
    pub fn offsetsAt(self: Line, index: Index) Offsets {
        const range = CTLineGetStringRange(self.handle);
        std.debug.assert(index >= range.location);
        std.debug.assert(index <= range.location + range.length); // CoreText would answer 0.
        var secondary: Float = 0;
        const primary = CTLineGetOffsetForStringIndex(self.handle, index, &secondary);
        return .{ .primary = primary, .secondary = secondary };
    }

    /// Where every character of the line starts, in one walk of it, which `offsetsAt` walks again
    /// for each. `out` has a place for each UTF-16 unit of the line, from its first, and gets the
    /// edge that the character starts on: the left, or the right in text from right to left. A
    /// unit inside an emoji, or between a letter and its accent, gets the end of the whole. Where
    /// the line ends is not among them: ask `offsetsAt` for that.
    pub fn copyCarets(self: Line, out: []Float) void {
        const range = CTLineGetStringRange(self.handle);
        std.debug.assert(range.location >= 0);
        std.debug.assert(out.len == @as(usize, @intCast(range.length)));
        if (out.len == 0) return;
        const unset = std.math.nan(Float);
        @memset(out, unset);
        const Walk = blocks.Block(CaretWalk, fn (Float, Index, bool, *bool) void);
        var walk = Walk.init(.{ .out = out, .first = range.location }, CaretWalk.visit);
        CTLineEnumerateCaretOffsets(self.handle, walk.ref());

        // The units inside a character, whose last has its end.
        var next = self.offsetsAt(range.location + range.length).primary;
        var remaining = out.len;
        while (remaining > 0) : (remaining -= 1) {
            const caret = &out[remaining - 1];
            if (std.math.isNan(caret.*)) caret.* = next;
            next = caret.*;
        }
    }
};

/// The texts of `spans`, joined in order, with how each is drawn. The caller releases it.
fn createString(
    spans: []const Line.Span,
    layout: Line.Layout,
) Error!*raw.struct___CFAttributedString {
    const string = try errors.checkPtr(raw.CFAttributedStringCreateMutable(null, 0));
    errdefer raw.CFRelease(string);
    var end: raw.CFIndex = 0;
    const has_colors = spans.len > 0 and spans[0].color != null;
    raw.CFAttributedStringBeginEditing(string);
    for (spans) |span| {
        std.debug.assert((span.color != null) == has_colors);
        const text = try cf.String.init(span.text);
        defer text.deinit();
        const at: raw.CFRange = .{ .location = end, .length = 0 };
        raw.CFAttributedStringReplaceString(string, at, text.toRaw());
        const range: raw.CFRange = .{ .location = end, .length = @intCast(text.length()) };
        setAttribute(string, range, kCTFontAttributeName, .{ .handle = span.font.handle });
        if (span.color) |color| {
            const value: cf.Type = .{ .handle = color.toRaw().? }; // It was made.
            setAttribute(string, range, kCTForegroundColorAttributeName, value);
        } else {
            const name = kCTForegroundColorFromContextAttributeName;
            setAttribute(string, range, name, cf.Boolean.of(true).asType());
        }
        try setLanguage(string, range, span.language);
        end += range.length;
    }
    if (layout.tab_interval) |interval| {
        const style = try createTabStyle(interval);
        defer raw.CFRelease(style);
        const all: raw.CFRange = .{ .location = 0, .length = end };
        setAttribute(string, all, kCTParagraphStyleAttributeName, .{ .handle = style });
    }
    raw.CFAttributedStringEndEditing(string);
    std.debug.assert(raw.CFAttributedStringGetLength(string) == end);
    return string;
}

/// A text that lines are made from, one for each row of it. Each row is laid out by itself, which
/// text from right to left needs, but with the whole text known, so that letters still join where
/// a row ends inside a word.
pub const Typesetter = struct {
    handle: *CTTypesetter,
    /// The length of the text, in UTF-16 units.
    unit_count: usize,

    /// For the texts of `spans`, joined in order as in `Line.initSpansWith`. It keeps what it
    /// needs of them.
    pub fn init(spans: []const Line.Span, layout: Line.Layout) Error!Typesetter {
        const string = try createString(spans, layout);
        defer raw.CFRelease(string);
        const created = CTTypesetterCreateWithAttributedString(string);
        return .{
            .handle = try errors.checkPtr(created),
            .unit_count = @intCast(raw.CFAttributedStringGetLength(string)),
        };
    }

    pub fn deinit(self: Typesetter) void {
        raw.CFRelease(self.handle);
    }

    /// The `unit_count` units from `first` as one row, which is yours to `deinit` and can outlive
    /// this. Places in it count from the start of the whole text. In a row from right to left, a
    /// space at its end is drawn left of the row's start, at less than 0.
    pub fn line(self: Typesetter, first: usize, unit_count: usize) Error!Line {
        std.debug.assert(unit_count > 0); // CoreText would take 0 to mean the rest of the text.
        std.debug.assert(first < self.unit_count);
        std.debug.assert(unit_count <= self.unit_count - first);
        const range: raw.CFRange = .{ .location = @intCast(first), .length = @intCast(unit_count) };
        return .{ .handle = try errors.checkPtr(CTTypesetterCreateLine(self.handle, range)) };
    }
};

/// What `Line.copyCarets` keeps while CoreText walks the line.
const CaretWalk = struct {
    out: []Float,
    /// The line's first unit, which is not 0 in a row of a longer text.
    first: Index,

    /// Called for both edges of each character, from left to right. The edge that it starts on
    /// comes with its first unit, and the other edge with its last.
    fn visit(self: *const CaretWalk, x: Float, index: Index, is_leading: bool, _: *bool) void {
        std.debug.assert(self.out.len > 0);
        const unit = std.math.cast(usize, index - self.first) orelse return;
        if (unit >= self.out.len) return;
        // The far edge counts only for a unit that no character starts at.
        if (is_leading or std.math.isNan(self.out[unit])) self.out[unit] = x;
    }
};

/// A paragraph's style with a tab stop at every multiple of `interval`, and
/// none of its own. The caller releases it.
fn createTabStyle(interval: Float) Error!*CTParagraphStyle {
    std.debug.assert(interval > 0);
    std.debug.assert(std.math.isFinite(interval));
    const none = try cf.Array.init(&.{});
    defer none.deinit();
    const stops = none.toRaw();
    const settings = [_]CTParagraphStyleSetting{
        .{
            .specifier = paragraph_tab_stops,
            .size = @sizeOf(raw.CFArrayRef),
            .value = .{ .array = &stops },
        },
        .{
            .specifier = paragraph_tab_interval,
            .size = @sizeOf(Float),
            .value = .{ .number = &interval },
        },
    };
    return errors.checkPtr(CTParagraphStyleCreate(&settings, settings.len));
}

/// Sets an attribute of part of a string.
fn setAttribute(
    string: raw.CFMutableAttributedStringRef,
    range: raw.CFRange,
    name: raw.CFStringRef,
    value: cf.Type,
) void {
    if (range.length == 0) return;
    raw.CFAttributedStringSetAttribute(string, range, name, value.handle);
}

/// null takes away the language that new text has from what is before it.
fn setLanguage(
    string: raw.CFMutableAttributedStringRef,
    range: raw.CFRange,
    language: ?[]const u8,
) Error!void {
    if (range.length == 0) return;
    const identifier = language orelse {
        raw.CFAttributedStringRemoveAttribute(string, range, kCTLanguageAttributeName);
        return;
    };
    std.debug.assert(identifier.len > 0);
    const name = try cf.String.init(identifier);
    defer name.deinit();
    setAttribute(string, range, kCTLanguageAttributeName, name.asType());
}

pub const RunIterator = struct {
    array: ?cf.Array,
    index: usize = 0,

    pub fn next(self: *RunIterator) ?Run {
        const array = self.array orelse return null;
        const item = array.at(self.index) orelse return null;
        self.index += 1;
        // R9 exception: this MAY cast an array's item, because a CFArray has no static type.
        // `array` MUST come from CTLineGetGlyphRuns, whose items are documented as CTRun.
        return .{ .handle = @ptrCast(@constCast(item.handle)) };
    }
};

/// Glyphs next to each other on a line, all in one font. The line owns it.
pub const Run = struct {
    handle: *CTRun,

    pub fn glyphCount(self: Run) usize {
        const count = CTRunGetGlyphCount(self.handle);
        return if (count < 0) 0 else @intCast(count);
    }

    /// The font the glyphs are from, which the line owns. It is not always
    /// the one the text was given: CoreText picks another for characters
    /// that one lacks.
    pub fn font(self: Run) ?Font {
        return .{ .handle = fontOf(self.handle) orelse return null };
    }

    /// Whether the run is of text read from right to left. Its glyphs are
    /// still in order from left to right, so their indices count down.
    pub fn isRightToLeft(self: Run) bool {
        return CTRunGetStatus(self.handle) & run_right_to_left != 0;
    }

    /// Whether the glyphs need a matrix of their own to be drawn as the
    /// line would draw them.
    pub fn hasMatrix(self: Run) bool {
        return CTRunGetStatus(self.handle) & run_has_matrix != 0;
    }

    /// Copies the glyphs into `out`, which has room for `glyphCount`, as
    /// the two below do with their part.
    pub fn copyGlyphs(self: Run, out: []GlyphId) void {
        std.debug.assert(out.len == self.glyphCount());
        if (out.len > 0) CTRunGetGlyphs(self.handle, whole_run, out.ptr);
    }

    /// Where each glyph's origin is, from the line's origin, with y up.
    pub fn copyPositions(self: Run, out: []Point) void {
        std.debug.assert(out.len == self.glyphCount());
        // R9 exception: this MAY cast, because `Point` is laid out as a CGPoint, which
        // `geometry.zig` asserts. The length MUST be the run's, as asserted above.
        if (out.len > 0) CTRunGetPositions(self.handle, whole_run, @ptrCast(out.ptr));
    }

    /// Where each glyph's character begins in the line's text, in UTF-16
    /// units.
    pub fn copyIndices(self: Run, out: []Index) void {
        std.debug.assert(out.len == self.glyphCount());
        if (out.len > 0) CTRunGetStringIndices(self.handle, whole_run, out.ptr);
    }
};

/// A length of 0 means all of it.
const whole_run: raw.CFRange = .{ .location = 0, .length = 0 };
const run_right_to_left: u32 = 1 << 0;
const run_has_matrix: u32 = 1 << 2;

/// Lays a string out and draws it in one call, for text that is drawn once.
/// Keep a `Line` instead when the same string is drawn repeatedly.
pub fn draw(
    ctx: Context,
    text: []const u8,
    font: Font,
    origin: Point,
    color: ?Color,
) Error!void {
    const line = try Line.init(text, font, color);
    defer line.deinit();
    line.drawAt(ctx, origin);
}

/// The advance width of `text` in `font`, without drawing it.
pub fn measure(text: []const u8, font: Font) Error!Line.Metrics {
    const line = try Line.init(text, font, null);
    defer line.deinit();
    return line.metrics();
}

// ---------------------------------------------------------------------
// The CoreText declarations this bridge uses.
//
// CoreText's headers declare block-typed callbacks throughout, which Zig's
// C translator cannot parse, so the framework is linked but not translated
// and these are written out by hand. Every one has been stable since macOS
// 10.5.
// ---------------------------------------------------------------------

// -- glyph outlines ------------------------------------------------------

/// One glyph of a laid-out line: which character it came from, where its
/// origin sits on the line, and its outline.
pub const Glyph = struct {
    /// The UTF-16 index of the character in the string the glyph draws.
    index: usize,
    /// The glyph's origin on the line, y up, from the line's origin.
    position: Point,
    /// The outline in the glyph's own coordinates (y up, origin on the
    /// baseline), or null for a glyph with nothing to draw, such as a space.
    path: ?Path,
};

/// The glyphs of `text` laid out in `font` as one line, each with its
/// outline: what an animation tool needs to draw, morph or write text as
/// shapes. Characters the font lacks come from the font CoreText falls back
/// to, so every glyph uses its own run's font. Free with `freeGlyphs`.
// R3 exception: this MAY allocate outside setup, because the glyph count is known only once the
// text is laid out. It MUST use only the allocator it is given, and free on every failure.
pub fn glyphs(allocator: std.mem.Allocator, text: []const u8, font: Font) CopyError![]Glyph {
    const line = try Line.init(text, font, null);
    defer line.deinit();

    var out: std.ArrayList(Glyph) = .empty;
    errdefer deinitGlyphs(allocator, &out);

    // Borrowed from the line, so there is nothing to release.
    const runs = cf.Array.fromRaw(CTLineGetGlyphRuns(line.handle)) orelse
        return out.toOwnedSlice(allocator);
    var it = runs.iterator();
    while (it.next()) |run| {
        // R9 exception: this MAY cast an array's item, because a CFArray has no static type.
        // `runs` MUST come from CTLineGetGlyphRuns, whose items are documented as CTRun.
        try appendRun(allocator, &out, @ptrCast(@constCast(run.handle)), font);
    }
    return out.toOwnedSlice(allocator);
}

/// Adds one run's glyphs to `out`, or, when it fails, none of them.
// R3 exception: this MAY take an allocator outside setup, because it is part of `glyphs`, which
// copies out a result whose length only the system knows. It MUST free on every failure.
fn appendRun(
    allocator: std.mem.Allocator,
    out: *std.ArrayList(Glyph),
    run: *CTRun,
    font: Font,
) CopyError!void {
    const n = std.math.cast(usize, CTRunGetGlyphCount(run)) orelse return Error.Failed;
    if (n == 0) return;
    const ids = try allocator.alloc(GlyphId, n);
    defer allocator.free(ids);
    const positions = try allocator.alloc(raw.CGPoint, n);
    defer allocator.free(positions);
    const indices = try allocator.alloc(Index, n);
    defer allocator.free(indices);
    // Reserved before any outline is made, so that nothing below can fail.
    try out.ensureUnusedCapacity(allocator, n);

    // A length of 0 means the whole run.
    const all: raw.CFRange = .{ .location = 0, .length = 0 };
    CTRunGetGlyphs(run, all, ids.ptr);
    CTRunGetPositions(run, all, positions.ptr);
    CTRunGetStringIndices(run, all, indices.ptr);

    const run_font = fontOf(run) orelse font.handle;
    for (ids, positions, indices) |id, p, index| {
        const outline = CTFontCreatePathForGlyph(run_font, id, null);
        out.appendAssumeCapacity(.{
            .index = @intCast(index),
            .position = .{ .x = p.x, .y = p.y },
            .path = if (outline) |o| Path{ .handle = o } else null,
        });
    }
}

/// The run's own font: CoreText may have substituted one.
fn fontOf(run: *CTRun) ?*CTFont {
    const attributes = CTRunGetAttributes(run) orelse return null;
    const value = raw.CFDictionaryGetValue(attributes, kCTFontAttributeName) orelse return null;
    // R9 exception: this MAY cast a dictionary's value, because a CFDictionary has no static type.
    // The key MUST be kCTFontAttributeName, whose value is documented as a CTFont.
    return @ptrCast(@constCast(value));
}

/// Frees a list that is still being built, with the outlines in it.
fn deinitGlyphs(allocator: std.mem.Allocator, list: *std.ArrayList(Glyph)) void {
    for (list.items) |g| if (g.path) |p| p.deinit();
    list.deinit(allocator);
}

// R3 exception: this MAY take an allocator outside setup, because it frees what `glyphs` allocated,
// with the allocator `glyphs` was given. It MUST free nothing else.
pub fn freeGlyphs(allocator: std.mem.Allocator, list: []Glyph) void {
    for (list) |g| if (g.path) |p| p.deinit();
    allocator.free(list);
}

pub const CTRun = opaque {};
extern fn CTLineGetGlyphRuns(line: *CTLine) raw.CFArrayRef;
extern fn CTRunGetGlyphCount(run: *CTRun) raw.CFIndex;
extern fn CTRunGetStatus(run: *CTRun) u32;
extern fn CTRunGetGlyphs(run: *CTRun, range: raw.CFRange, buffer: [*c]raw.CGGlyph) void;
extern fn CTRunGetPositions(run: *CTRun, range: raw.CFRange, buffer: [*c]raw.CGPoint) void;
extern fn CTRunGetStringIndices(run: *CTRun, range: raw.CFRange, buffer: [*c]raw.CFIndex) void;
extern fn CTRunGetAttributes(run: *CTRun) raw.CFDictionaryRef;
extern fn CTFontCreatePathForGlyph(
    font: *CTFont,
    glyph: raw.CGGlyph,
    matrix: ?*const raw.CGAffineTransform,
) ?*const raw.struct_CGPath;

pub const CTFont = opaque {};
pub const CTFontDescriptor = opaque {};
pub const CTLine = opaque {};
pub const CTTypesetter = opaque {};

const ui_font_user_fixed_pitch: u32 = 1;
const ui_font_system: u32 = 2;
const trait_color_glyphs: u32 = 1 << 13;
const paragraph_tab_stops: u32 = 4;
const paragraph_tab_interval: u32 = 5;

pub const CTParagraphStyle = opaque {};
const CTParagraphStyleSetting = extern struct {
    specifier: u32,
    size: usize,
    /// To `size` bytes, of the type that goes with `specifier`.
    value: extern union { array: *const raw.CFArrayRef, number: *const Float },
};
extern fn CTParagraphStyleCreate(
    settings: [*]const CTParagraphStyleSetting,
    count: usize,
) ?*CTParagraphStyle;

extern fn CTFontCreateWithName(
    name: raw.CFStringRef,
    points: raw.CGFloat,
    matrix: ?*const raw.CGAffineTransform,
) ?*CTFont;
extern fn CTFontCreateUIFontForLanguage(
    ui_type: u32,
    points: raw.CGFloat,
    language: raw.CFStringRef,
) ?*CTFont;
extern fn CTFontDescriptorCreateWithAttributes(
    attributes: raw.CFDictionaryRef,
) ?*CTFontDescriptor;
extern fn CTFontCreateWithFontDescriptor(
    descriptor: *const anyopaque,
    points: raw.CGFloat,
    matrix: ?*const raw.CGAffineTransform,
) ?*CTFont;
extern fn CTFontDescriptorCreateMatchingFontDescriptors(
    descriptor: *CTFontDescriptor,
    mandatory: raw.CFSetRef,
) raw.CFArrayRef;
extern fn CTFontManagerCreateFontDescriptorsFromData(data: raw.CFDataRef) raw.CFArrayRef;
extern fn CTFontManagerRegisterFontsForURL(
    url: raw.CFURLRef,
    scope: u32,
    details: *raw.CFErrorRef,
) bool;
extern fn CTFontManagerUnregisterFontsForURL(
    url: raw.CFURLRef,
    scope: u32,
    details: *raw.CFErrorRef,
) bool;
extern fn CTFontDescriptorCopyAttribute(
    descriptor: *const anyopaque,
    name: raw.CFStringRef,
) raw.CFTypeRef;
extern fn CTFontCreateCopyWithAttributes(
    font: *CTFont,
    points: raw.CGFloat,
    matrix: ?*const raw.CGAffineTransform,
    descriptor: ?*CTFontDescriptor,
) ?*CTFont;
extern fn CTFontGetSize(font: *CTFont) raw.CGFloat;
extern fn CTFontGetAscent(font: *CTFont) raw.CGFloat;
extern fn CTFontGetDescent(font: *CTFont) raw.CGFloat;
extern fn CTFontGetLeading(font: *CTFont) raw.CGFloat;
extern fn CTFontGetSymbolicTraits(font: *CTFont) u32;
extern fn CTFontGetGlyphsForCharacters(
    font: *CTFont,
    characters: [*c]const u16,
    glyphs: [*c]raw.CGGlyph,
    count: raw.CFIndex,
) bool;
extern fn CTFontGetBoundingRectsForGlyphs(
    font: *CTFont,
    orientation: u32,
    glyphs: [*c]const raw.CGGlyph,
    rects: [*c]raw.CGRect,
    count: raw.CFIndex,
) raw.CGRect;
extern fn CTFontDrawGlyphs(
    font: *CTFont,
    glyphs: [*c]const raw.CGGlyph,
    positions: [*c]const raw.CGPoint,
    count: usize,
    context: raw.CGContextRef,
) void;
extern fn CTFontCopyFullName(font: *CTFont) raw.CFStringRef;

extern fn CTLineCreateWithAttributedString(string: *const anyopaque) ?*CTLine;
extern fn CTTypesetterCreateWithAttributedString(string: *const anyopaque) ?*CTTypesetter;
extern fn CTTypesetterCreateLine(typesetter: *CTTypesetter, range: raw.CFRange) ?*CTLine;
extern fn CTLineCreateTruncatedLine(
    line: *CTLine,
    width: f64,
    truncation: u32,
    token: ?*CTLine,
) ?*CTLine;
extern fn CTLineGetGlyphCount(line: *CTLine) raw.CFIndex;
extern fn CTLineDraw(line: *CTLine, context: raw.CGContextRef) void;
extern fn CTLineGetTypographicBounds(
    line: *CTLine,
    ascent: ?*raw.CGFloat,
    descent: ?*raw.CGFloat,
    leading: ?*raw.CGFloat,
) f64;
extern fn CTLineGetImageBounds(line: *CTLine, context: raw.CGContextRef) raw.CGRect;
extern fn CTLineGetStringRange(line: *CTLine) raw.CFRange;
extern fn CTLineGetStringIndexForPosition(line: *CTLine, position: raw.CGPoint) raw.CFIndex;
extern fn CTLineGetOffsetForStringIndex(
    line: *CTLine,
    index: raw.CFIndex,
    secondary: ?*raw.CGFloat,
) raw.CGFloat;

extern fn CTLineEnumerateCaretOffsets(
    line: *CTLine,
    block: blocks.BlockRef(fn (Float, Index, bool, *bool) void),
) void;

extern const kCTFontAttributeName: raw.CFStringRef;
extern const kCTFontFamilyNameAttribute: raw.CFStringRef;
extern const kCTFontTraitsAttribute: raw.CFStringRef;
extern const kCTFontWeightTrait: raw.CFStringRef;
extern const kCTFontSlantTrait: raw.CFStringRef;
extern const kCTFontWidthTrait: raw.CFStringRef;
extern const kCTFontFeatureSettingsAttribute: raw.CFStringRef;
extern const kCTFontOpenTypeFeatureTag: raw.CFStringRef;
extern const kCTFontOpenTypeFeatureValue: raw.CFStringRef;
extern const kCTForegroundColorAttributeName: raw.CFStringRef;
extern const kCTLanguageAttributeName: raw.CFStringRef;
extern const kCTParagraphStyleAttributeName: raw.CFStringRef;
extern const kCTForegroundColorFromContextAttributeName: raw.CFStringRef;

test "a font reports the metrics it was asked for" {
    const font = try Font.initSystem(24);
    defer font.deinit();

    try std.testing.expectEqual(@as(Float, 24), font.size());
    try std.testing.expect(font.ascent() > 0);
    try std.testing.expect(font.descent() > 0);
    try std.testing.expect(font.lineHeight() > font.ascent());

    const name = try font.fullName(std.testing.allocator);
    defer std.testing.allocator.free(name);
    try std.testing.expect(name.len > 0);
}

fn testExpectName(choice: Font.Choice, expected: []const u8) !void {
    const font = try Font.initChoice(choice);
    defer font.deinit();
    try std.testing.expectEqual(choice.points, font.size());
    const name = try font.fullName(std.testing.allocator);
    defer std.testing.allocator.free(name);
    try std.testing.expectEqualStrings(expected, name);
}

test "a font is chosen by family, weight and slant" {
    const family = "Helvetica Neue";
    try testExpectName(.{ .family = family, .points = 13 }, "Helvetica Neue");
    try testExpectName(.{ .family = family, .points = 13, .weight = 0.4 }, "Helvetica Neue Bold");
    const italic: Font.Choice = .{ .family = family, .points = 13, .italic = true };
    try testExpectName(italic, "Helvetica Neue Italic");
    try testExpectName(
        .{ .family = family, .points = 13, .weight = 0.4, .italic = true },
        "Helvetica Neue Bold Italic",
    );
}

test "the system font comes in weights and italic" {
    var widths: [3]Float = undefined;
    for (&widths, [_]Float{ -0.4, 0, 0.4 }) |*width, weight| {
        const font = try Font.initChoice(.{ .points = 13, .weight = weight });
        defer font.deinit();
        width.* = (try measure("Hamburgefonts", font)).width;
    }
    try std.testing.expect(widths[0] != widths[1]);
    try std.testing.expect(widths[2] > widths[1]);

    const italic = try Font.initChoice(.{ .points = 13, .italic = true });
    defer italic.deinit();
    const name = try italic.fullName(std.testing.allocator);
    defer std.testing.allocator.free(name);
    try std.testing.expect(std.mem.indexOf(u8, name, "Italic") != null);
}

test "a font at another size is the one made at that size" {
    for ([_]Font.Choice{
        .{ .points = 13, .weight = 0.4 },
        .{ .points = 13, .family = "Helvetica Neue", .italic = true },
    }) |choice| {
        const font = try Font.initChoice(choice);
        defer font.deinit();
        const larger = try font.withSize(24);
        defer larger.deinit();
        try std.testing.expectEqual(24, larger.size());
        try std.testing.expect(!larger.eql(font));
        const back = try larger.withSize(13);
        defer back.deinit();
        try std.testing.expect(back.eql(font));
        try std.testing.expectEqual(font.hash(), back.hash());
    }
}

test "an unknown family still gives a font" {
    const font = try Font.initChoice(.{ .family = "No Such Family", .points = 9 });
    defer font.deinit();
    try std.testing.expectEqual(9, font.size());
}

test "a glyph is drawn where it says it is" {
    const font = try Font.init("Helvetica", 20);
    defer font.deinit();
    const ctx = try Context.initBitmap(.{ .width = 32, .height = 32, .bitmap_info = .mask8 });
    defer ctx.deinit();
    const glyph = font.glyphFor('L').?; // Helvetica has the Latin letters.
    const bounds = font.glyphBounds(glyph);
    try std.testing.expect(bounds.size.width > 5);
    try std.testing.expect(bounds.size.height > 10);
    font.drawGlyph(ctx, glyph, .init(8, 6));

    const stride = ctx.bitmapBytesPerRow();
    const pixels = ctx.bitmapData().?; // It is a bitmap.
    var left: usize = 32;
    var top: usize = 32;
    for (0..32) |y| for (0..32) |x| {
        if (pixels[y * stride + x] == 0) continue;
        left = @min(left, x);
        top = @min(top, y);
    };
    const bounds_left: usize = @floor(8 + bounds.origin.x);
    const bounds_top: usize = @floor(32 - (6 + bounds.origin.y + bounds.size.height));
    try std.testing.expectEqual(bounds_left, left);
    try std.testing.expectEqual(bounds_top, top);
}

test "glyphs drawn together look as they do one by one" {
    const font = try Font.init("Helvetica", 20);
    defer font.deinit();
    const together = try Context.initBitmap(.{ .width = 64, .height = 32, .bitmap_info = .mask8 });
    defer together.deinit();
    const apart = try Context.initBitmap(.{ .width = 64, .height = 32, .bitmap_info = .mask8 });
    defer apart.deinit();
    const pair = [_]GlyphId{ font.glyphFor('L').?, font.glyphFor('g').? }; // As above.
    const origins = [_]Point{ .init(4.25, 6), .init(30, 9.5) };
    font.drawGlyphs(together, &pair, &origins);
    for (pair, origins) |glyph, origin| font.drawGlyph(apart, glyph, origin);
    font.drawGlyphs(together, &.{}, &.{});

    const size = together.bitmapBytesPerRow() * 32;
    const pixels = together.bitmapData().?[0..size]; // It is a bitmap.
    try std.testing.expectEqualSlices(u8, apart.bitmapData().?[0..size], pixels);
    try std.testing.expect(std.mem.indexOfNone(u8, pixels, &.{0}) != null);
}

test "fonts say whether they are the same, and whether they have colours" {
    const a = try Font.init("Helvetica", 20);
    defer a.deinit();
    const b = try Font.init("Helvetica", 20);
    defer b.deinit();
    const larger = try Font.init("Helvetica", 21);
    defer larger.deinit();
    const emoji = try Font.init("Apple Color Emoji", 20);
    defer emoji.deinit();
    try std.testing.expect(a.eql(b));
    try std.testing.expectEqual(a.hash(), b.hash());
    try std.testing.expect(!a.eql(larger));
    try std.testing.expect(!a.hasColorGlyphs());
    try std.testing.expect(emoji.hasColorGlyphs());
    try std.testing.expectEqual(null, a.glyphFor(0x1f600));
    try std.testing.expect(emoji.glyphFor(0x1f600) != null);
}

test "measuring gives a width that grows with the text" {
    const font = try Font.initMonospaced(12);
    defer font.deinit();

    const short = try measure("i", font);
    const long = try measure("iiiiiiiiii", font);

    try std.testing.expect(short.width > 0);
    try std.testing.expect(long.width > short.width);
    // A fixed-pitch font advances by the same amount per character.
    try std.testing.expectApproxEqAbs(short.width * 10, long.width, 0.001);
}

test "a line knows how many glyphs it laid out" {
    const font = try Font.initSystem(12);
    defer font.deinit();

    const line = try Line.init("abc", font, null);
    defer line.deinit();

    try std.testing.expectEqual(@as(usize, 3), line.glyphCount());
    try std.testing.expect(line.metrics().ascent > 0);
}

test "drawing text marks the context" {
    const ctx = try Context.initBitmap(.{ .width = 64, .height = 32 });
    defer ctx.deinit();

    const font = try Font.initSystem(20);
    defer font.deinit();

    // No text matrix to undo, because this context is not flipped.
    ctx.setFillColor(.rgb(1, 1, 1));
    try draw(ctx, "Hg", font, .init(2, 8), null);

    // Something was drawn: at least one pixel is no longer transparent.
    const pixels = ctx.bitmapData().?;
    var painted: usize = 0;
    var i: usize = 3;
    while (i < pixels.len) : (i += 4) {
        if (pixels[i] != 0) painted += 1;
    }
    try std.testing.expect(painted > 0);
}

test "the foreground colour can be bound to the line instead of the context" {
    const ctx = try Context.initBitmap(.{ .width = 64, .height = 32 });
    defer ctx.deinit();

    const font = try Font.initSystem(20);
    defer font.deinit();

    const red = try Color.initSrgb(.rgb(1, 0, 0));
    defer red.deinit();

    // The fill colour is green, but the line carries red.
    ctx.setFillColor(.rgb(0, 1, 0));
    try draw(ctx, "W", font, .init(2, 8), red);

    const pixels = ctx.bitmapData().?;
    var saw_red = false;
    var i: usize = 0;
    while (i + 4 <= pixels.len) : (i += 4) {
        // B, G, R, A
        if (pixels[i + 3] > 200 and pixels[i + 2] > 200 and pixels[i + 1] < 64) saw_red = true;
    }
    try std.testing.expect(saw_red);
}

/// Draws "l" a little way into a pixel, and answers how many pixels are partly covered, with the
/// sum of all the coverage.
fn testCoverage(quality: Context.GlyphQuality, x: Float) Error![2]u32 {
    const ctx = try Context.initBitmap(.{ .width = 32, .height = 32, .bitmap_info = .mask8 });
    defer ctx.deinit();
    const font = try Font.init("Helvetica", 24);
    defer font.deinit();
    ctx.setGlyphQuality(quality);
    try draw(ctx, "l", font, .init(x, 8), null);
    var result: [2]u32 = .{ 0, 0 };
    for (ctx.bitmapData().?) |value| { // It is a bitmap.
        if (value > 0 and value < 255) result[0] += 1;
        result[1] += value;
    }
    return result;
}

test "glyphs are drawn between pixels only when asked to" {
    const hard = try testCoverage(.{ .antialias = false }, 4.5);
    try std.testing.expectEqual(0, hard[0]);
    try std.testing.expect(hard[1] > 0);

    const between = try testCoverage(.{}, 4.3);
    try std.testing.expect(between[0] > 0);
    try std.testing.expect(!std.meta.eql(between, try testCoverage(.{}, 4)));

    const whole: Context.GlyphQuality = .{ .subpixel_positions = false };
    try std.testing.expectEqual(try testCoverage(whole, 4), try testCoverage(whole, 4.3));
}

test "glyph outlines for a word" {
    const font = try Font.init("Helvetica", 100);
    defer font.deinit();
    const list = try glyphs(std.testing.allocator, "Hi x", font);
    defer freeGlyphs(std.testing.allocator, list);
    try std.testing.expectEqual(@as(usize, 4), list.len);
    try std.testing.expect(list[0].path != null);
    try std.testing.expect(list[2].path == null or list[2].path.?.isEmpty()); // the space
    try std.testing.expect(list[1].position.x > list[0].position.x);
    try std.testing.expectEqual(@as(usize, 3), list[3].index);
    const Count = struct {
        n: usize = 0,
        fn add(self: *@This(), _: path_mod.Element) void {
            self.n += 1;
        }
    };
    var count: Count = .{};
    list[0].path.?.apply(&count, Count.add);
    try std.testing.expect(count.n > 4);
}

fn testCopyGlyphs(allocator: std.mem.Allocator, font: Font) !void {
    freeGlyphs(allocator, try glyphs(allocator, "Hi x", font));
}

test "glyphs leaks nothing when any allocation fails" {
    const font = try Font.init("Helvetica", 12);
    defer font.deinit();
    try std.testing.checkAllAllocationFailures(std.testing.allocator, testCopyGlyphs, .{font});
}

test "glyph IDs and indices need nothing from the raw layer" {
    const font = try Font.init("Helvetica", 20);
    defer font.deinit();
    const line = try Line.init("Ab", font, null);
    defer line.deinit();
    var runs = line.runs();
    const run = runs.next().?; // The line has text.
    var ids: [2]GlyphId = undefined;
    var indices: [2]Index = undefined;
    run.copyGlyphs(&ids);
    run.copyIndices(&indices);
    try std.testing.expectEqual([2]GlyphId{ font.glyphFor('A').?, font.glyphFor('b').? }, ids);
    try std.testing.expectEqual([2]Index{ 0, 1 }, indices);
    // Aliases, so that callers written against the raw names still compile.
    try std.testing.expect(GlyphId == raw.CGGlyph);
    try std.testing.expect(Index == raw.CFIndex);
}

test "a line in several fonts gives its glyphs" {
    const font = try Font.init("Helvetica", 20);
    defer font.deinit();
    const bold = try Font.init("Helvetica-Bold", 20);
    defer bold.deinit();
    const line = try Line.initSpans(&.{
        .{ .text = "ab", .font = font },
        .{ .text = "", .font = bold },
        .{ .text = "cd", .font = bold },
        .{ .text = "\u{1f600}e", .font = font },
    });
    defer line.deinit();

    const expected = [_]struct { count: usize, font: ?Font, first: Index }{
        .{ .count = 2, .font = font, .first = 0 },
        .{ .count = 2, .font = bold, .first = 2 },
        .{ .count = 1, .font = null, .first = 4 }, // From another font, two units long.
        .{ .count = 1, .font = font, .first = 6 },
    };
    var runs = line.runs();
    var x: Float = -1;
    for (expected) |want| {
        const run = runs.next().?; // As many as expected.
        try std.testing.expectEqual(want.count, run.glyphCount());
        try std.testing.expect(!run.hasMatrix());
        try std.testing.expect(!run.isRightToLeft());
        const used = run.font().?; // Every run has one.
        if (want.font) |f| try std.testing.expect(used.eql(f));
        try std.testing.expectEqual(want.font == null, used.hasColorGlyphs());

        var ids: [2]GlyphId = undefined;
        var positions: [2]Point = undefined;
        var indices: [2]Index = undefined;
        run.copyGlyphs(ids[0..want.count]);
        run.copyPositions(positions[0..want.count]);
        run.copyIndices(indices[0..want.count]);
        try std.testing.expectEqual(want.first, indices[0]);
        for (ids[0..want.count], positions[0..want.count]) |id, position| {
            try std.testing.expect(id != 0);
            try std.testing.expect(position.x > x);
            x = position.x;
        }
    }
    try std.testing.expectEqual(null, runs.next());
}

test "tabs go to multiples of the interval" {
    const font = try Font.init("Helvetica", 20);
    defer font.deinit();
    const width = (try measure(" ", font)).width;
    // 30 is past the 12 stops that a style has unless it is told otherwise.
    for ([_]usize{ 1, 2, 30 }) |tabs| {
        const text: [31]u8 = @splat('\t');
        const spans = [_]Line.Span{
            .{ .text = " ", .font = font },
            .{ .text = text[0..tabs], .font = font },
        };
        const line = try Line.initSpansWith(&spans, .{ .tab_interval = 4 * width });
        defer line.deinit();
        const wanted = 4 * width * @as(Float, @floatFromInt(tabs));
        try std.testing.expectApproxEqAbs(wanted, line.metrics().width, 0.01);
    }
    const plain = try Line.initSpans(&.{.{ .text = "\t", .font = font }});
    defer plain.deinit();
    try std.testing.expect(@abs(plain.metrics().width - 4 * width) > 1);
    const empty = try Line.initSpansWith(&.{}, .{ .tab_interval = 10 });
    defer empty.deinit();
    try std.testing.expectEqual(0, empty.glyphCount());
}

test "text from right to left counts down" {
    const font = try Font.initSystem(20);
    defer font.deinit();
    const line = try Line.initSpans(&.{.{ .text = "\u{5d0}\u{5d1}\u{5d2}", .font = font }});
    defer line.deinit();
    var runs = line.runs();
    const run = runs.next().?; // The line has text.
    try std.testing.expect(run.isRightToLeft());
    var indices: [3]Index = undefined;
    run.copyIndices(&indices);
    try std.testing.expectEqual([3]Index{ 2, 1, 0 }, indices);
}

test "each span keeps its own colour" {
    const font = try Font.init("Helvetica", 24);
    defer font.deinit();
    const red = try Color.initSrgb(.rgb(1, 0, 0));
    defer red.deinit();
    const ctx = try Context.initBitmap(.{ .width = 64, .height = 32 });
    defer ctx.deinit();
    const green = try Color.initSrgb(.rgb(0, 1, 0));
    defer green.deinit();
    const line = try Line.initSpans(&.{
        .{ .text = "W", .font = font, .color = red },
        .{ .text = "W", .font = font, .color = green },
    });
    defer line.deinit();
    line.drawAt(ctx, .init(4, 8));
    const middle: usize = @trunc(4 + line.metrics().width / 2);
    const pixels = ctx.bitmapData().?; // It is a bitmap.
    const stride = ctx.bitmapBytesPerRow();
    var reds: [2]usize = .{ 0, 0 };
    var greens: [2]usize = .{ 0, 0 };
    for (0..32) |y| for (0..64) |x| {
        const pixel = pixels[y * stride + x * 4 ..][0..4]; // B, G, R, A
        const side: usize = if (x < middle) 0 else 1;
        if (pixel[2] > 200 and pixel[1] < 50) reds[side] += 1;
        if (pixel[1] > 200 and pixel[2] < 50) greens[side] += 1;
    };
    try std.testing.expect(reds[0] > 10);
    try std.testing.expect(greens[1] > 10);
    try std.testing.expectEqual(0, greens[0]);
    try std.testing.expectEqual(0, reds[1]);
}

test "a line without text has no runs" {
    const line = try Line.initSpans(&.{});
    defer line.deinit();
    var runs = line.runs();
    try std.testing.expectEqual(null, runs.next());
    try std.testing.expectEqual(0, line.glyphCount());
}

test "an empty string has no glyphs" {
    const font = try Font.initSystem(12);
    defer font.deinit();
    const list = try glyphs(std.testing.allocator, "", font);
    defer freeGlyphs(std.testing.allocator, list);
    try std.testing.expectEqual(@as(usize, 0), list.len);
}

test "counting a font's references" {
    const font = try Font.init("Helvetica", 17);
    defer font.deinit();
    const before = font.retainCount();
    const again = font.retain();
    try std.testing.expectEqual(before + 1, font.retainCount());
    again.deinit();
    try std.testing.expectEqual(before, font.retainCount());
}

/// Where the glyph for the character at `index` starts, from the line's runs.
fn testGlyphStart(line: Line, index: Index) !Float {
    var runs = line.runs();
    while (runs.next()) |run| {
        var indices: [8]Index = undefined;
        var positions: [8]Point = undefined;
        const count = run.glyphCount();
        run.copyIndices(indices[0..count]);
        run.copyPositions(positions[0..count]);
        for (indices[0..count], positions[0..count]) |found, position| {
            if (found == index) return position.x;
        }
    }
    return error.TestUnexpectedResult;
}

fn testExpectOffsets(line: Line, index: Index, offsets: [2]Float) !void {
    const found = line.offsetsAt(index);
    try std.testing.expectApproxEqAbs(offsets[0], found.primary, 0.01);
    try std.testing.expectApproxEqAbs(offsets[1], found.secondary, 0.01);
    try std.testing.expectEqual(offsets[0] != offsets[1], found.isSplit());
}

test "places in a line count UTF-16 units, and never split an emoji or an accent" {
    const font = try Font.init("Helvetica", 20);
    defer font.deinit();
    // An emoji of two units, and an e with an accent of its own unit: each is one character in the
    // middle, from the index 1 to the index 3.
    for ([_][]const u8{ "a\u{1f600}b", "ae\u{301}b" }) |text| {
        const line = try Line.init(text, font, null);
        defer line.deinit();
        const width = line.metrics().width;
        const middle = try testGlyphStart(line, 1);
        const last = try testGlyphStart(line, 3);
        try std.testing.expect(0 < middle and middle < last and last < width);

        for ([_]Float{ 0, middle, last, last, width }, 0..) |x, index| {
            try testExpectOffsets(line, @intCast(index), .{ x, x });
        }
        const cases = [_]struct { x: Float, index: Index }{
            .{ .x = -50, .index = 0 },
            .{ .x = middle * 0.25, .index = 0 },
            .{ .x = middle * 0.75, .index = 1 },
            .{ .x = middle + (last - middle) * 0.25, .index = 1 },
            .{ .x = middle + (last - middle) * 0.75, .index = 3 },
            .{ .x = last + (width - last) * 0.25, .index = 3 },
            .{ .x = last + (width - last) * 0.75, .index = 4 },
            .{ .x = width + 50, .index = 4 },
        };
        for (cases) |case| {
            try std.testing.expectEqual(case.index, line.indexAt(.init(case.x, 0)));
        }
    }
}

test "a place where the direction changes is drawn in two" {
    const font = try Font.init("Helvetica", 20);
    defer font.deinit();
    // Two letters and a space, three Hebrew letters, then a space and a letter. The Hebrew is drawn
    // with its first letter, 3, on the right and its last, 5, on the left.
    const line = try Line.init("ab \u{5d0}\u{5d1}\u{5d2} c", font, null);
    defer line.deinit();
    const left = try testGlyphStart(line, 5);
    const right = try testGlyphStart(line, 6);
    try std.testing.expect(left < right);
    try testExpectOffsets(line, 3, .{ left, right });
    try testExpectOffsets(line, 6, .{ left, right });

    // Inside the Hebrew there is one place, on the right of the letter that it is before.
    const first = try testGlyphStart(line, 3);
    const second = try testGlyphStart(line, 4);
    try std.testing.expect(second < first);
    try testExpectOffsets(line, 4, .{ first, first });
    try testExpectOffsets(line, 5, .{ second, second });

    // On the first letter, the place before it is on its right.
    try std.testing.expectEqual(3, line.indexAt(.init(first + (right - first) * 0.75, 0)));
    try std.testing.expectEqual(4, line.indexAt(.init(first + (right - first) * 0.25, 0)));
}

test "a line without text has one place, and no index at a position" {
    const font = try Font.init("Helvetica", 20);
    defer font.deinit();
    const line = try Line.init("", font, null);
    defer line.deinit();
    try std.testing.expectEqual(null, line.indexAt(.init(0, 0)));
    try testExpectOffsets(line, 0, .{ 0, 0 });
}

/// Checks `copyCarets` against `offsetsAt`, which walks the line for each place. How many units
/// have an answer that is neither of its two.
fn testCountOtherCarets(text: []const u8, name: []const u8) !usize {
    const font = try Font.init(name, 20);
    defer font.deinit();
    const line = try Line.init(text, font, null);
    defer line.deinit();
    var carets: [64]Float = undefined;
    const count = try std.unicode.calcUtf16LeLen(text);
    line.copyCarets(carets[0..count]);
    var others: usize = 0;
    for (carets[0..count], 0..) |caret, index| {
        try std.testing.expect(std.math.isFinite(caret));
        const offsets = line.offsetsAt(@intCast(index));
        const is_primary = @abs(caret - offsets.primary) < 0.01;
        const is_secondary = @abs(caret - offsets.secondary) < 0.01;
        if (!is_primary and !is_secondary) others += 1;
    }
    return others;
}

test "every caret of a line in one walk is one that offsetsAt gives" {
    const texts = [_][]const u8{
        "AVATAR To", // Kerned.
        "office ffi", // Ligatures, in the fonts that have them.
        "a\u{1f468}\u{200d}\u{1f469}\u{200d}\u{1f467}b", // One emoji of eight units.
        "ae\u{301}b", // An accent of its own unit.
        "\u{20000}x\u{20001}y", // Chinese, outside the BMP.
        "ab \u{5d0}\u{5d1}\u{5d2} c", // Hebrew inside Latin.
        "\u{628}\u{650}\u{633}\u{652}\u{645}", // Arabic with marks.
        "\u{644}\u{627}\u{628}", // Arabic with a ligature.
        "\u{1e900}\u{1e901}\u{1e902}", // Adlam: from right to left, and outside the BMP.
        "\u{5d0}\u{5d1}  ", // Spaces that end a line from right to left.
        "a\tb\n",
    };
    for ([_][]const u8{ "Helvetica", "Hoefler Text", "Geeza Pro", "Menlo" }) |name| {
        for (texts) |text| {
            try std.testing.expectEqual(0, try testCountOtherCarets(text, name));
        }
    }
}

test "a unit inside a character has its caret at the end of the whole" {
    const font = try Font.init("Helvetica", 20);
    defer font.deinit();
    // An emoji of units 1 and 2, and then an e and its accent, 3 and 4.
    const line = try Line.init("a\u{1f600}e\u{301}b", font, null);
    defer line.deinit();
    var carets: [6]Float = undefined;
    line.copyCarets(&carets);
    const emoji = try testGlyphStart(line, 1);
    const letter = try testGlyphStart(line, 3);
    const last = try testGlyphStart(line, 5);
    for ([_]Float{ 0, emoji, letter, letter, last, last }, carets) |wanted, caret| {
        try std.testing.expectApproxEqAbs(wanted, caret, 0.01);
    }

    // `offsetsAt` says 0 inside an emoji that ends a line, inside a flag, and inside the second of
    // the two Hindi characters.
    const end_line = try Line.init("a\u{1f600}", font, null);
    defer end_line.deinit();
    var units: [3]Float = undefined;
    end_line.copyCarets(&units);
    try std.testing.expectApproxEqAbs(end_line.metrics().width, units[2], 0.01);
    const flag = try Line.init("\u{1f1e6}\u{1f1fa}x", font, null);
    defer flag.deinit();
    var ends: [5]Float = undefined;
    flag.copyCarets(&ends);
    const after = try testGlyphStart(flag, 4);
    for ([_]Float{ 0, after, after, after, after }, ends) |wanted, end| {
        try std.testing.expectApproxEqAbs(wanted, end, 0.01);
    }
    const hindi = try Line.init("\u{915}\u{94d}\u{937}\u{924}\u{94d}\u{930}\u{93f}", font, null);
    defer hindi.deinit();
    var places: [7]Float = undefined;
    hindi.copyCarets(&places);
    const width = hindi.metrics().width;
    const middle = places[3];
    try std.testing.expect(middle > 0 and middle < width);
    for ([_]Float{ 0, middle, middle, middle, width, width, width }, places) |wanted, place| {
        try std.testing.expectApproxEqAbs(wanted, place, 0.01);
    }
}

test "text from right to left has its carets on the right of each letter" {
    const font = try Font.init("Helvetica", 20);
    defer font.deinit();
    const line = try Line.init("\u{5d0}\u{5d1}\u{5d2}", font, null);
    defer line.deinit();
    var carets: [3]Float = undefined;
    line.copyCarets(&carets);
    try std.testing.expectApproxEqAbs(line.metrics().width, carets[0], 0.01);
    try std.testing.expectApproxEqAbs(try testGlyphStart(line, 0), carets[1], 0.01);
    try std.testing.expectApproxEqAbs(try testGlyphStart(line, 1), carets[2], 0.01);
}

test "a line without text has no carets, and a long line has them all" {
    const font = try Font.init("Helvetica", 20);
    defer font.deinit();
    const empty = try Line.init("", font, null);
    defer empty.deinit();
    empty.copyCarets(&.{});

    const text: [4000]u8 = @splat('m');
    const line = try Line.init(&text, font, null);
    defer line.deinit();
    const references = cast.retainCount(line.handle);
    const gpa = std.testing.allocator;
    const carets = try gpa.alloc(Float, text.len);
    defer gpa.free(carets);
    line.copyCarets(carets);
    try std.testing.expectEqual(references, cast.retainCount(line.handle));
    const step = line.metrics().width / @as(Float, @floatFromInt(text.len));
    for (carets, 0..) |caret, index| {
        const wanted = step * @as(Float, @floatFromInt(index));
        try std.testing.expectApproxEqAbs(wanted, caret, 0.1);
    }
}

extern fn CTFontCopyPostScriptName(font: *CTFont) raw.CFStringRef;
extern const kCTFontNameAttribute: raw.CFStringRef;

/// How many faces of `family` there are, checking that a font of each is that face.
fn testCountFaces(family: []const u8) !usize {
    const gpa = std.testing.allocator;
    const faces = try Faces.init(family) orelse return 0;
    defer faces.deinit();
    for (0..faces.count()) |index| {
        const face = faces.at(index);
        const font = try Font.initFace(face, 13);
        defer font.deinit();
        try std.testing.expectEqual(13, font.size());

        const found = cf.String.fromRaw(CTFontCopyPostScriptName(font.handle)).?; // Fonts have one.
        defer found.deinit();
        const name = try found.toOwnedSlice(gpa);
        defer gpa.free(name);
        const wanted_name = cf.Type.fromRaw(
            CTFontDescriptorCopyAttribute(face.descriptor.handle, kCTFontNameAttribute),
        ).?; // So have their faces.
        defer wanted_name.deinit();
        const wanted = try wanted_name.as(cf.String).?.toOwnedSlice(gpa);
        defer gpa.free(wanted);
        try std.testing.expectEqualStrings(wanted, name);
    }
    return faces.count();
}

/// Whether `faces` has one of normal width with this weight, upright or italic.
fn testHasFace(faces: Faces, weight: Float, is_italic: bool) bool {
    for (0..faces.count()) |index| {
        const face = faces.at(index);
        const is_near = @abs(face.weight - weight) < 0.01;
        if (is_near and (face.slant > 0) == is_italic and face.width == 0) return true;
    }
    return false;
}

test "a family lists its faces, with weights, slants and widths" {
    try std.testing.expectEqual(4, try testCountFaces("Menlo"));
    try std.testing.expect(try testCountFaces("Helvetica Neue") >= 14);
    for ([_][]const u8{ "Menlo", "Helvetica Neue", "menlo" }) |family| {
        const faces = (try Faces.init(family)).?; // Part of macOS.
        defer faces.deinit();
        for ([_]Float{ 0, 0.4 }) |weight| {
            try std.testing.expect(testHasFace(faces, weight, false));
            try std.testing.expect(testHasFace(faces, weight, true));
        }
    }

    // Menlo has no medium face, which `initChoice` hides. Helvetica Neue's heaviest is condensed.
    const menlo = (try Faces.init("Menlo")).?; // Part of macOS.
    defer menlo.deinit();
    try std.testing.expect(!testHasFace(menlo, 0.23, false));
    const helvetica = (try Faces.init("Helvetica Neue")).?; // Part of macOS.
    defer helvetica.deinit();
    try std.testing.expect(testHasFace(helvetica, 0.23, false));
    var heaviest = helvetica.at(0);
    for (1..helvetica.count()) |index| {
        const face = helvetica.at(index);
        if (face.weight > heaviest.weight) heaviest = face;
    }
    try std.testing.expect(heaviest.width < 0);
}

test "a family that is not installed has no faces, and nothing in its place" {
    for ([_][]const u8{ "No Such Family", "", "\u{1f600}" }) |family| {
        try std.testing.expectEqual(null, try Faces.init(family));
    }
    try std.testing.expectError(error.Failed, Faces.init("\xff"));
}

test "reading the faces of a family leaves no reference" {
    const faces = (try Faces.init("Menlo")).?; // Part of macOS.
    defer faces.deinit();
    const before = faces.at(0).descriptor.retainCount();
    for (0..100) |_| {
        const font = try Font.initFace(faces.at(0), 13);
        font.deinit();
    }
    // A font may be kept by the system's cache, but not one for each time.
    try std.testing.expect(faces.at(0).descriptor.retainCount() < before + 10);
}

/// CoreText's own rows, to compare with. What it gives out is untyped here, as it is in an array.
const test_frame = struct {
    extern fn CTFramesetterCreateWithAttributedString(string: *const anyopaque) raw.CFTypeRef;
    extern fn CTFramesetterCreateFrame(
        framesetter: *const anyopaque,
        range: raw.CFRange,
        path: raw.CGPathRef,
        attributes: raw.CFDictionaryRef,
    ) raw.CFTypeRef;
    extern fn CTFrameGetLines(frame: *const anyopaque) raw.CFArrayRef;
    extern fn CTLineGetStringRange(line: *const anyopaque) raw.CFRange;
    extern fn CTLineGetGlyphRuns(line: *const anyopaque) raw.CFArrayRef;
};

fn testExpectSameRuns(wanted: RunIterator, found: RunIterator) !void {
    var wanted_runs = wanted;
    var found_runs = found;
    while (wanted_runs.next()) |wanted_run| {
        const found_run = found_runs.next() orelse return error.TestExpectedEqual;
        const count = wanted_run.glyphCount();
        try std.testing.expectEqual(count, found_run.glyphCount());
        try std.testing.expectEqual(wanted_run.isRightToLeft(), found_run.isRightToLeft());
        try std.testing.expect(wanted_run.font().?.eql(found_run.font().?)); // Runs have one.
        var glyph_ids: [2][64]GlyphId = undefined;
        var indices: [2][64]Index = undefined;
        for ([_]Run{ wanted_run, found_run }, 0..) |run, side| {
            run.copyGlyphs(glyph_ids[side][0..count]);
            run.copyIndices(indices[side][0..count]);
        }
        try std.testing.expectEqualSlices(GlyphId, glyph_ids[0][0..count], glyph_ids[1][0..count]);
        try std.testing.expectEqualSlices(Index, indices[0][0..count], indices[1][0..count]);
    }
    try std.testing.expectEqual(null, found_runs.next());
}

/// Lays `text` out in a frame, and makes each of its rows again. How many rows there are.
fn testCompareRows(text: []const u8, font: Font, width: Float) !usize {
    const spans = [_]Line.Span{.{ .text = text, .font = font }};
    const string = try createString(&spans, .{});
    defer raw.CFRelease(string);
    const setter = test_frame.CTFramesetterCreateWithAttributedString(string).?; // It has text.
    defer raw.CFRelease(setter);
    const path = raw.CGPathCreateWithRect(Rect.init(0, 0, width, 1000).toRaw(), null);
    defer raw.CGPathRelease(path);
    const frame = test_frame.CTFramesetterCreateFrame(setter, whole_run, path, null).?; // Likewise.
    defer raw.CFRelease(frame);

    const typesetter = try Typesetter.init(&spans, .{});
    defer typesetter.deinit();
    const rows = cf.Array.fromRaw(test_frame.CTFrameGetLines(frame)).?; // A frame has a list.
    var end: Index = 0;
    for (0..rows.count()) |index| {
        const wanted = rows.at(index).?.handle; // Within the count.
        const range = test_frame.CTLineGetStringRange(wanted);
        try std.testing.expectEqual(end, range.location);
        end += range.length;
        const row = try typesetter.line(@intCast(range.location), @intCast(range.length));
        defer row.deinit();
        const array = cf.Array.fromRaw(test_frame.CTLineGetGlyphRuns(wanted));
        try testExpectSameRuns(.{ .array = array }, row.runs());
    }
    try std.testing.expectEqual(typesetter.unit_count, @as(usize, @intCast(end)));
    return rows.count();
}

const test_hebrew = "\u{5e9}\u{5dc}\u{5d5}\u{5dd} \u{5e2}\u{5d5}\u{5dc}\u{5dd} " ++
    "\u{5d0}\u{5d1}\u{5d2} \u{5d3}\u{5d4}\u{5d5} \u{5d6}\u{5d7}\u{5d8}";
const test_arabic = "\u{645}\u{631}\u{62d}\u{628}\u{627} \u{628}\u{627}\u{644}" ++
    "\u{639}\u{627}\u{644}\u{645} \u{643}\u{64e}\u{62a}\u{64e}\u{628}";

test "rows of a text are those that CoreText lays out in a frame" {
    const font = try Font.init("Helvetica", 20);
    defer font.deinit();
    const texts = [_][]const u8{
        test_hebrew,
        test_arabic,
        "one " ++ test_hebrew ++ " two " ++ test_arabic ++ " three",
        "office \u{1f468}\u{200d}\u{1f469}\u{200d}\u{1f467} \u{20000}\u{20001} e\u{301} last",
    };
    for (texts) |text| {
        try std.testing.expect(try testCompareRows(text, font, 80) >= 2);
        try std.testing.expectEqual(1, try testCompareRows(text, font, 10_000));
    }
}

test "a row of a whole text is the line of it" {
    const font = try Font.init("Helvetica", 20);
    defer font.deinit();
    const bold = try Font.init("Helvetica-Bold", 20);
    defer bold.deinit();
    const spans = [_]Line.Span{
        .{ .text = "ab\t", .font = font },
        .{ .text = test_hebrew, .font = bold },
        .{ .text = "", .font = font },
        .{ .text = "\u{1f600}\tc", .font = font },
    };
    const layout: Line.Layout = .{ .tab_interval = 50 };
    const wanted = try Line.initSpansWith(&spans, layout);
    defer wanted.deinit();
    const typesetter = try Typesetter.init(&spans, layout);
    defer typesetter.deinit();
    const row = try typesetter.line(0, typesetter.unit_count);
    defer row.deinit();
    try testExpectSameRuns(wanted.runs(), row.runs());
    try std.testing.expectApproxEqAbs(wanted.metrics().width, row.metrics().width, 0.01);
}

test "places in a later row count from the start of the text" {
    const font = try Font.init("Helvetica", 20);
    defer font.deinit();
    const typesetter = try Typesetter.init(&.{.{ .text = test_hebrew, .font = font }}, .{});
    defer typesetter.deinit();
    // The second word, and the space after it.
    const row = try typesetter.line(5, 5);
    defer row.deinit();
    var carets: [5]Float = undefined;
    row.copyCarets(&carets);
    for (carets, 5..) |caret, index| {
        const offsets = row.offsetsAt(@intCast(index));
        try std.testing.expectApproxEqAbs(offsets.primary, caret, 0.01);
    }
    // It is read from the right, and the space that ends it is left of its start.
    try std.testing.expect(carets[0] > carets[3]);
    try std.testing.expectApproxEqAbs(0, carets[4], 0.01);
    try std.testing.expect(row.offsetsAt(10).primary < -5);
    try std.testing.expectEqual(5, row.indexAt(.init(carets[0] - 1, 0)));
}

test "letters still join where a row ends inside a word" {
    const font = try Font.init("Geeza Pro", 20);
    defer font.deinit();
    const typesetter = try Typesetter.init(
        &.{.{ .text = "\u{628}\u{628}\u{628}", .font = font }},
        .{},
    );
    defer typesetter.deinit();
    const alone = try Line.init("\u{628}", font, null);
    defer alone.deinit();
    var isolated: [1]GlyphId = undefined;
    var alone_runs = alone.runs();
    alone_runs.next().?.copyGlyphs(&isolated); // It has text.
    for (0..3) |start| {
        const row = try typesetter.line(start, 1);
        defer row.deinit();
        var runs = row.runs();
        var joined: [1]GlyphId = undefined;
        runs.next().?.copyGlyphs(&joined); // It has text.
        try std.testing.expect(joined[0] != isolated[0]);
    }
}

test "a typesetter of no text has no rows, and rows leave no reference" {
    const font = try Font.init("Helvetica", 20);
    defer font.deinit();
    const empty = try Typesetter.init(&.{}, .{});
    defer empty.deinit();
    try std.testing.expectEqual(0, empty.unit_count);

    const typesetter = try Typesetter.init(&.{.{ .text = "a\u{1f600}", .font = font }}, .{});
    defer typesetter.deinit();
    try std.testing.expectEqual(3, typesetter.unit_count);
    const before = cast.retainCount(typesetter.handle);
    for (0..10) |_| {
        const row = try typesetter.line(1, 2);
        row.deinit();
    }
    try std.testing.expectEqual(before, cast.retainCount(typesetter.handle));
}

/// The name of the font that CoreText takes for the run `index` of `spans`.
fn testExpectRunFont(spans: []const Line.Span, index: usize, wanted: []const u8) !void {
    const line = try Line.initSpans(spans);
    defer line.deinit();
    var runs = line.runs();
    for (0..index) |_| _ = runs.next();
    const run = runs.next() orelse return error.TestExpectedEqual;
    const name = try run.font().?.fullName(std.testing.allocator); // Every run has one.
    defer std.testing.allocator.free(name);
    errdefer std.debug.print("found {s}\n", .{name});
    try std.testing.expect(std.mem.startsWith(u8, name, wanted));
}

test "a text's language chooses how its characters are drawn" {
    const font = try Font.init("Helvetica", 20);
    defer font.deinit();
    const shared = "\u{76f4}\u{9aa8}\u{4ee4}"; // In Chinese, Japanese and Korean, each its own way.
    const Case = struct { language: []const u8, name: []const u8 };
    const cases = [_]Case{
        .{ .language = "ja", .name = "Hiragino Sans" },
        .{ .language = "zh-Hans", .name = "PingFang SC" },
        .{ .language = "zh-Hant", .name = "PingFang TC" },
        .{ .language = "ko", .name = "Apple SD Gothic Neo" },
    };
    for (cases) |case| {
        const span: Line.Span = .{ .text = shared, .font = font, .language = case.language };
        try testExpectRunFont(&.{span}, 0, case.name);
    }
    // Each span has its own, and one of no text takes none.
    const spans = [_]Line.Span{
        .{ .text = shared, .font = font, .language = "ja" },
        .{ .text = "", .font = font, .language = "zh-Hant" },
        .{ .text = shared, .font = font, .language = "ko" },
    };
    try testExpectRunFont(&spans, 0, "Hiragino Sans");
    try testExpectRunFont(&spans, 1, "Apple SD Gothic Neo");
}

test "a span without a language does not take that of the one before it" {
    const font = try Font.init("Helvetica", 20);
    defer font.deinit();
    const shared = "\u{76f4}\u{9aa8}\u{4ee4}";
    const plain = try Line.initSpans(&.{.{ .text = shared, .font = font }});
    defer plain.deinit();
    var plain_runs = plain.runs();
    const wanted = plain_runs.next().?.font().?; // There is text.
    // The fonts of two languages, so that one at least is not the default of whoever runs this.
    for ([_][]const u8{ "ko", "zh-Hant" }) |language| {
        const line = try Line.initSpans(&.{
            .{ .text = shared, .font = font, .language = language },
            .{ .text = "a", .font = font },
            .{ .text = shared, .font = font },
        });
        defer line.deinit();
        var runs = line.runs();
        var last = runs.next().?; // There is text.
        while (runs.next()) |run| last = run;
        try std.testing.expect(last.font().?.eql(wanted));
    }
}

/// Whether `line` draws the character at `index`.
fn testHasIndex(line: Line, index: Index) bool {
    var runs = line.runs();
    while (runs.next()) |run| {
        var indices: [32]Index = undefined;
        const count = run.glyphCount();
        run.copyIndices(indices[0..count]);
        if (std.mem.indexOfScalar(Index, indices[0..count], index) != null) return true;
    }
    return false;
}

test "a line that is too long is cut where it is asked to be" {
    const font = try Font.init("Helvetica", 20);
    defer font.deinit();
    const token = try Line.init("\u{2026}", font, null);
    defer token.deinit();
    const line = try Line.init("The quick brown fox jumps", font, null);
    defer line.deinit();

    const Case = struct { where: Line.Truncation, has_start: bool, has_end: bool };
    for ([_]Case{
        .{ .where = .start, .has_start = false, .has_end = true },
        .{ .where = .end, .has_start = true, .has_end = false },
        .{ .where = .middle, .has_start = true, .has_end = true },
    }) |case| {
        const cut = line.truncated(100, case.where, token).?; // The token fits.
        defer cut.deinit();
        try std.testing.expect(cut.metrics().width <= 100);
        try std.testing.expect(cut.metrics().width > 80);
        // The token's own glyph has a place too, but never one of these.
        try std.testing.expectEqual(case.has_start, testHasIndex(cut, 1));
        try std.testing.expect(!testHasIndex(cut, 12));
        try std.testing.expectEqual(case.has_end, testHasIndex(cut, 24));
    }

    const bare = line.truncated(100, .end, null).?; // More than one letter's width.
    defer bare.deinit();
    try std.testing.expect(bare.metrics().width <= 100);
    try std.testing.expect(testHasIndex(bare, 0));
    try std.testing.expect(!testHasIndex(bare, 24));
}

test "a line that fits is not cut, and one without room for the token is null" {
    const font = try Font.init("Helvetica", 20);
    defer font.deinit();
    const token = try Line.init("\u{2026}", font, null);
    defer token.deinit();
    const line = try Line.init("jumps", font, null);
    defer line.deinit();
    const width = line.metrics().width;

    const references = cast.retainCount(line.handle);
    for ([_]Float{ width, width + 1, 1000 }) |room| {
        const whole = line.truncated(room, .end, token).?; // All of it fits.
        defer whole.deinit();
        try std.testing.expectEqual(line.glyphCount(), whole.glyphCount());
        try std.testing.expectEqual(width, whole.metrics().width);
    }
    try std.testing.expectEqual(references, cast.retainCount(line.handle));

    const only_token = line.truncated(token.metrics().width, .end, token).?; // Just enough.
    defer only_token.deinit();
    try std.testing.expectEqual(1, only_token.glyphCount());
    try std.testing.expectEqual(null, line.truncated(5, .end, token));
    try std.testing.expectEqual(null, line.truncated(0, .end, token));

    const empty = try Line.init("", font, null);
    defer empty.deinit();
    const nothing = empty.truncated(50, .end, token).?; // Nothing needs cutting.
    defer nothing.deinit();
    try std.testing.expectEqual(0, nothing.glyphCount());
}

test "a cut leaves emoji whole, and follows the way the text reads" {
    const font = try Font.init("Helvetica", 20);
    defer font.deinit();
    const token = try Line.init("\u{2026}", font, null);
    defer token.deinit();

    // Three flags of four units each, from the third unit.
    const flag = "\u{1f1eb}\u{1f1f7}";
    const flags = try Line.init("ab" ++ flag ++ flag ++ flag, font, null);
    defer flags.deinit();
    const cut = flags.truncated(70, .end, token).?; // The token fits.
    defer cut.deinit();
    try std.testing.expect(testHasIndex(cut, 2));
    for ([_]Index{ 3, 4, 5, 7, 10 }) |inside| {
        try std.testing.expect(!testHasIndex(cut, inside));
    }

    const hebrew = try Line.init(test_hebrew, font, null);
    defer hebrew.deinit();
    const end_cut = hebrew.truncated(70, .end, token).?; // Likewise.
    defer end_cut.deinit();
    try std.testing.expect(testHasIndex(end_cut, 0));
    try std.testing.expect(!testHasIndex(end_cut, 10));
    // Its end is on the left, and so is the token.
    var runs = end_cut.runs();
    const first = runs.next().?; // The token at least.
    try std.testing.expectEqual(token.glyphCount(), first.glyphCount());
}

test "a cut line is never wider than asked, whatever the width" {
    const font = try Font.init("Helvetica", 20);
    defer font.deinit();
    const token = try Line.init("\u{2026}", font, null);
    defer token.deinit();
    // Ligatures, an accent of its own, and a character outside the BMP.
    const line = try Line.init("office caf\u{65}\u{301} fi\u{1f600}ne", font, null);
    defer line.deinit();
    const width_min: u32 = @intFromFloat(@ceil(token.metrics().width));
    const width_max: u32 = @intFromFloat(@ceil(line.metrics().width));
    try std.testing.expect(width_max > width_min);
    for (width_min..width_max + 1) |width| {
        const room: Float = @floatFromInt(width);
        const cut = line.truncated(room, .end, token).?; // The token fits.
        defer cut.deinit();
        try std.testing.expect(cut.metrics().width <= room + 0.001);
    }
}

/// How many glyphs `text` takes in `font`.
fn testCountGlyphs(text: []const u8, font: Font) !usize {
    const line = try Line.init(text, font, null);
    defer line.deinit();
    return line.glyphCount();
}

test "a font's ligatures can be turned off, and on again" {
    const font = try Font.init("Helvetica", 20);
    defer font.deinit();
    try std.testing.expectEqual(1, try testCountGlyphs("fi", font));

    const apart = try font.withFeatures(&.{.{ .tag = "liga", .value = 0 }});
    defer apart.deinit();
    try std.testing.expectEqual(2, try testCountGlyphs("fi", apart));
    try std.testing.expectEqual(20, apart.size());
    try std.testing.expect(!apart.eql(font)); // A table of fonts keeps them apart.
    try std.testing.expectEqual(1, try testCountGlyphs("fi", font)); // It is as it was.

    const joined = try apart.withFeatures(&.{.{ .tag = "liga" }});
    defer joined.deinit();
    try std.testing.expectEqual(1, try testCountGlyphs("fi", joined));
}

test "features add to those there are, and stay at another size" {
    const font = try Font.initSystem(20);
    defer font.deinit();
    // The system's font has narrow ones, unless it is asked for digits of one width.
    const ones = (try measure("1111", font)).width;
    try std.testing.expect(ones < (try measure("0000", font)).width);

    const columns = try font.withFeatures(&.{.{ .tag = "tnum" }});
    defer columns.deinit();
    const both = try columns.withFeatures(&.{.{ .tag = "smcp" }});
    defer both.deinit();
    const large = try both.withSize(40);
    defer large.deinit();
    try std.testing.expectEqual(40, large.size());
    for ([_]Font{ columns, both, large }) |changed| {
        const wide = (try measure("0000", changed)).width;
        try std.testing.expectApproxEqAbs(wide, (try measure("1111", changed)).width, 0.001);
    }
    // Small capitals are drawn with other glyphs.
    const plain_a = try testFirstGlyph("a", columns);
    try std.testing.expect(plain_a != try testFirstGlyph("a", both));
    try std.testing.expectEqual(try testFirstGlyph("a", both), try testFirstGlyph("a", large));

    // Two at once are as one after the other.
    const together = try font.withFeatures(&.{ .{ .tag = "tnum" }, .{ .tag = "smcp" } });
    defer together.deinit();
    try std.testing.expectEqual(try testFirstGlyph("1", both), try testFirstGlyph("1", together));
    try std.testing.expectEqual(try testFirstGlyph("a", both), try testFirstGlyph("a", together));
}

fn testFirstGlyph(text: []const u8, font: Font) !GlyphId {
    const line = try Line.init(text, font, null);
    defer line.deinit();
    var runs = line.runs();
    const run = runs.next() orelse return error.TestNoGlyphs;
    var found: [1]GlyphId = undefined;
    run.copyGlyphs(&found); // One character, in one glyph.
    return found[0];
}

test "a feature that the font lacks, or none, changes nothing" {
    const font = try Font.init("Helvetica", 20);
    defer font.deinit();
    for ([_][]const Font.Feature{ &.{}, &.{.{ .tag = "zzzz" }} }) |features| {
        const same = try font.withFeatures(features);
        defer same.deinit();
        try std.testing.expect(same.eql(font));
        try std.testing.expectEqual(font.hash(), same.hash());
        try std.testing.expectEqual(1, try testCountGlyphs("fi", same));
    }
}

/// A family that Terminal brings along for itself, so no other program has it.
const test_font_path = "/System/Applications/Utilities/Terminal.app/Contents/Resources/Fonts/" ++
    "SFMono-Terminal.ttf";
const test_font_family = "SF Mono Terminal";

test "the fonts of a file are found by family once they are registered" {
    try std.testing.expectEqual(null, try Faces.init(test_font_family));
    try registerFonts(test_font_path);
    {
        errdefer unregisterFonts(test_font_path) catch |err| {
            std.debug.print("the fonts stay registered: {t}\n", .{err});
        };
        const faces = try Faces.init(test_font_family) orelse return error.TestFamilyMissing;
        defer faces.deinit();
        const font = try Font.initChoice(.{ .family = test_font_family, .points = 13 });
        defer font.deinit();
        const name = try font.fullName(std.testing.allocator);
        defer std.testing.allocator.free(name);
        try std.testing.expect(std.mem.startsWith(u8, name, test_font_family));
        try std.testing.expect(font.glyphFor('a') != null);

        // The second time changes nothing.
        try std.testing.expectError(error.AlreadyRegistered, registerFonts(test_font_path));
        const again = try Faces.init(test_font_family) orelse return error.TestFamilyMissing;
        defer again.deinit();
        try std.testing.expectEqual(faces.count(), again.count());
    }
    try unregisterFonts(test_font_path);
    try std.testing.expectEqual(null, try Faces.init(test_font_family));
    try std.testing.expectError(error.NotRegistered, unregisterFonts(test_font_path));
}

test "a file without fonts says what is wrong with it" {
    try std.testing.expectError(error.FileNotFound, registerFonts("/no/such/font.ttf"));
    try std.testing.expectError(error.NotFontFile, registerFonts("/etc/hosts"));
    try std.testing.expectError(error.NotFontFile, registerFonts("/etc")); // A folder.
    try std.testing.expectError(error.NotRegistered, unregisterFonts("/no/such/font.ttf"));
}

test "every code of the font manager has its error" {
    const Case = struct { code: raw.CFIndex, expected: RegisterError };
    for ([_]Case{
        .{ .code = 101, .expected = error.FileNotFound },
        .{ .code = 102, .expected = error.AccessDenied },
        .{ .code = 103, .expected = error.NotFontFile },
        .{ .code = 104, .expected = error.NotFontFile },
        .{ .code = 105, .expected = error.AlreadyRegistered },
        .{ .code = 201, .expected = error.NotRegistered },
        .{ .code = 202, .expected = error.InUse },
        .{ .code = 305, .expected = error.DuplicateName },
        .{ .code = 301, .expected = error.Failed },
        .{ .code = 0, .expected = error.Failed },
    }) |case| try std.testing.expectEqual(case.expected, registerErrorOf(case.code));
}

test "fonts in memory are used without registering them" {
    const gpa = std.testing.allocator;
    const size_max = 1 << 20;
    const cwd = std.Io.Dir.cwd();
    const contents = try cwd.readFileAlloc(std.testing.io, test_font_path, gpa, .limited(size_max));
    defer gpa.free(contents);
    const faces = faces: {
        const data = try cf.Data.init(contents);
        defer data.deinit(); // The faces keep what they need.
        break :faces try Faces.initData(data) orelse return error.TestNoFaces;
    };
    defer faces.deinit();

    var bold: u32 = 0;
    for (0..faces.count()) |index| {
        const face = faces.at(index);
        if (face.weight > 0.3) bold += 1;
        const font = try Font.initFace(face, 13);
        defer font.deinit();
        const name = try font.fullName(gpa);
        defer gpa.free(name);
        try std.testing.expect(std.mem.startsWith(u8, name, test_font_family));
    }
    try std.testing.expect(bold >= 1);
    // It stays between those who have the faces.
    try std.testing.expectEqual(null, try Faces.init(test_font_family));

    for ([_][]const u8{ "", "not a font" }) |junk| {
        const data = try cf.Data.init(junk);
        defer data.deinit();
        try std.testing.expectEqual(null, try Faces.initData(data));
    }
}
