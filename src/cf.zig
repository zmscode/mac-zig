//! Just enough CoreFoundation to work CoreGraphics.
//!
//! This is not a CoreFoundation binding. It covers the types that appear in
//! CoreGraphics signatures -- strings for colour space and font names, data
//! for image bytes, dictionaries for the options bags, arrays and numbers
//! for the window list -- and stops there, but for `FileDescriptor`, which
//! wakes the main run loop, and `Tokenizer`, which finds where a line of
//! text can break. Anything else is in `cg.raw`.
//!
//! ## The one rule
//!
//! CoreFoundation's ownership rule is in the *name* of the call that gave
//! you the object:
//!
//! - a name with **Create** or **Copy** in it hands over a reference that is
//!   yours, and you must release it;
//! - a name with **Get** in it hands over a borrowed reference that is
//!   valid only as long as its owner is, and releasing it is a bug.
//!
//! This binding keeps the rule visible: anything with a `deinit` is yours,
//! and anything returned without one is borrowed. Where a borrowed value
//! needs to outlive its owner, `retain` makes it yours and pairs with
//! `deinit`.
//!
//! R5 exception: a function MAY have no assertion, because most of them only convert their
//! arguments and call Apple's API. What comes back is outside data, so it MUST be handled as
//! an error or a null, not asserted. A function with a contract of its own MUST assert it.

const std = @import("std");
const raw = @import("mac_raw");
const errors = @import("errors.zig");
const cast = @import("cast.zig");
const dispatch = @import("dispatch/dispatch.zig");

const Error = errors.Error;
const CopyError = errors.CopyError;

/// `kCFAllocatorDefault`, which is null and means "the default allocator".
/// CoreFoundation allocates its own memory; a Zig allocator never reaches
/// it. The allocator-taking calls in this module are the ones that copy
/// *out* of CoreFoundation and into memory you own.
const default_allocator: raw.CFAllocatorRef = null;

/// An untyped reference, for the calls that take or return `CFTypeRef`.
///
/// `extern` so that a `[]const Type` is laid out exactly like the C array of
/// pointers that `CFArrayCreate` wants, which is what lets `Array.init`
/// avoid a temporary allocation.
pub const Type = extern struct {
    // R9 exception: the handle MAY be untyped, because `CFTypeRef` is: the typed wrappers above
    // it narrow it. It MUST be a live CoreFoundation object.
    handle: *const anyopaque,

    pub fn fromRaw(value: raw.CFTypeRef) ?Type {
        return .{ .handle = value orelse return null };
    }

    pub inline fn toRaw(self: Type) raw.CFTypeRef {
        return self.handle;
    }

    pub fn retain(self: Type) Type {
        return .{ .handle = raw.CFRetain(self.handle).? };
    }

    /// How many references there are, only for a test that looks for leaks:
    /// compare the counts before and after. The system holds references of
    /// its own, so one count alone says nothing.
    pub fn retainCount(self: Type) usize {
        const count = raw.CFGetRetainCount(self.handle);
        std.debug.assert(count > 0); // The caller has one.
        return @intCast(count);
    }

    pub fn deinit(self: Type) void {
        raw.CFRelease(self.handle);
    }

    pub fn typeId(self: Type) raw.CFTypeID {
        return raw.CFGetTypeID(self.handle);
    }

    pub fn eql(self: Type, other: Type) bool {
        return raw.CFEqual(self.handle, other.handle) != 0;
    }

    /// The object as a `String`, the way `CFCopyDescription` renders it.
    /// Owned by the caller.
    pub fn description(self: Type) Error!String {
        return .{ .handle = try errors.checkPtr(raw.CFCopyDescription(self.handle)) };
    }

    /// The object as one of this module's types, or null when it is
    /// something else. This is how a value pulled out of a dictionary or an
    /// array gets narrowed, since those hold `CFTypeRef`.
    pub fn as(self: Type, comptime T: type) ?T {
        if (self.typeId() != T.typeId()) return null;
        // R9 exception: this MAY cast the handle, because `CFTypeRef` has no static type. The
        // type ID MUST have been checked first, and `T.typeId` MUST be the ID of `T.handle`.
        return .{ .handle = @ptrCast(self.handle) };
    }
};

/// A UTF-16 string. `init` copies; the result is yours.
pub const String = struct {
    handle: *const raw.struct___CFString,

    pub fn typeId() raw.CFTypeID {
        return raw.CFStringGetTypeID();
    }

    /// Copies `text`, which must be valid UTF-8.
    pub fn init(text: []const u8) Error!String {
        const created = raw.CFStringCreateWithBytes(
            default_allocator,
            text.ptr,
            @intCast(text.len),
            raw.kCFStringEncodingUTF8,
            0,
        );
        return .{ .handle = try errors.checkPtr(created) };
    }

    pub fn deinit(self: String) void {
        raw.CFRelease(self.handle);
    }

    pub fn retain(self: String) String {
        return .{ .handle = cast.retain(self.handle) };
    }

    pub fn asType(self: String) Type {
        return .{ .handle = self.handle };
    }

    pub fn fromRaw(value: raw.CFStringRef) ?String {
        return .{ .handle = value orelse return null };
    }

    pub inline fn toRaw(self: String) raw.CFStringRef {
        return self.handle;
    }

    /// The length in UTF-16 code units, which is what CoreFoundation counts
    /// and is *not* the number of bytes a UTF-8 copy will need.
    pub fn length(self: String) usize {
        return @intCast(raw.CFStringGetLength(self.handle));
    }

    /// A UTF-8 copy in memory the caller owns.
    ///
    /// CoreFoundation will sometimes hand out a pointer to its own UTF-8
    /// bytes and sometimes refuse, depending on how the string was made, so
    /// this always copies rather than exposing a borrowed slice that is
    /// only sometimes available.
    // R3 exception: this MAY allocate outside setup, because the length is known only once the
    // string exists. It MUST use only the allocator it is given, and free on every failure.
    pub fn toOwnedSlice(self: String, allocator: std.mem.Allocator) CopyError![]u8 {
        const utf16_len = raw.CFStringGetLength(self.handle);
        const max = raw.CFStringGetMaximumSizeForEncoding(utf16_len, raw.kCFStringEncodingUTF8);
        // kCFNotFound, which is negative: the string is too long to measure.
        const len_max = std.math.cast(usize, max) orelse return Error.Failed;
        const buffer = try allocator.alloc(u8, len_max + 1);
        errdefer allocator.free(buffer);

        if (raw.CFStringGetCString(
            self.handle,
            buffer.ptr,
            @intCast(buffer.len),
            raw.kCFStringEncodingUTF8,
        ) == 0) return Error.Failed;

        // A successful CFStringGetCString always ends what it wrote with a 0.
        const len = std.mem.findScalar(u8, buffer, 0) orelse return Error.Failed;
        std.debug.assert(len <= len_max);
        return allocator.realloc(buffer, len);
    }
};

/// An immutable byte buffer. This is what an encoded PNG comes back as and
/// what a decoder is handed.
pub const Data = struct {
    handle: *const raw.struct___CFData,

    pub fn typeId() raw.CFTypeID {
        return raw.CFDataGetTypeID();
    }

    /// Copies `contents`.
    pub fn init(contents: []const u8) Error!Data {
        const created = raw.CFDataCreate(default_allocator, contents.ptr, @intCast(contents.len));
        return .{ .handle = try errors.checkPtr(created) };
    }

    pub fn deinit(self: Data) void {
        raw.CFRelease(self.handle);
    }

    pub fn retain(self: Data) Data {
        return .{ .handle = cast.retain(self.handle) };
    }

    pub fn asType(self: Data) Type {
        return .{ .handle = self.handle };
    }

    pub fn fromRaw(value: raw.CFDataRef) ?Data {
        return .{ .handle = value orelse return null };
    }

    pub inline fn toRaw(self: Data) raw.CFDataRef {
        return self.handle;
    }

    /// The bytes, borrowed from CoreFoundation. Valid until this `Data` is
    /// released; copy them if they need to outlive it.
    pub fn bytes(self: Data) []const u8 {
        const len: usize = @intCast(raw.CFDataGetLength(self.handle));
        const base = raw.CFDataGetBytePtr(self.handle);
        if (base == null or len == 0) return &.{};
        return base[0..len];
    }
};

/// A growable byte buffer. An encoder writes into one of these when the
/// destination is memory rather than a file.
pub const MutableData = struct {
    handle: *raw.struct___CFData,

    /// `capacity` of 0 means unbounded.
    // R2 exception: a `capacity` of 0 MAY grow without a limit, because an encoder's output size
    // is not known beforehand. Whoever passes 0 MUST write an amount they bounded themselves.
    pub fn init(capacity: usize) Error!MutableData {
        const created = raw.CFDataCreateMutable(default_allocator, @intCast(capacity));
        return .{ .handle = try errors.checkPtr(created) };
    }

    pub fn deinit(self: MutableData) void {
        raw.CFRelease(self.handle);
    }

    pub fn append(self: MutableData, extra: []const u8) void {
        raw.CFDataAppendBytes(self.handle, extra.ptr, @intCast(extra.len));
    }

    /// The same buffer seen as immutable. Borrowed, not a copy -- do not
    /// `deinit` the result.
    pub fn asData(self: MutableData) Data {
        return .{ .handle = self.handle };
    }

    pub fn bytes(self: MutableData) []const u8 {
        return self.asData().bytes();
    }

    pub inline fn toRaw(self: MutableData) raw.CFMutableDataRef {
        return self.handle;
    }
};

/// A boxed number. CoreFoundation stores the width it was given and
/// converts on the way out, so a value written as an integer reads back as
/// a float without complaint.
pub const Number = struct {
    handle: *const raw.struct___CFNumber,

    pub fn typeId() raw.CFTypeID {
        return raw.CFNumberGetTypeID();
    }

    pub fn initInt(value: i64) Error!Number {
        var storage = value;
        const created = raw.CFNumberCreate(default_allocator, raw.kCFNumberSInt64Type, &storage);
        return .{ .handle = try errors.checkPtr(created) };
    }

    pub fn initFloat(value: f64) Error!Number {
        var storage = value;
        const created = raw.CFNumberCreate(default_allocator, raw.kCFNumberDoubleType, &storage);
        return .{ .handle = try errors.checkPtr(created) };
    }

    pub fn deinit(self: Number) void {
        raw.CFRelease(self.handle);
    }

    pub fn asType(self: Number) Type {
        return .{ .handle = self.handle };
    }

    pub fn fromRaw(value: raw.CFNumberRef) ?Number {
        return .{ .handle = value orelse return null };
    }

    pub inline fn toRaw(self: Number) raw.CFNumberRef {
        return self.handle;
    }

    /// True when the value was stored as a float. Reading an integer out of
    /// one of those truncates.
    pub fn isFloat(self: Number) bool {
        return raw.CFNumberIsFloatType(self.handle) != 0;
    }

    /// The value as an integer, truncating a float.
    pub fn toInt(self: Number) i64 {
        var value: i64 = 0;
        // False only says the conversion lost something, as documented above;
        // the nearest value is stored either way.
        _ = raw.CFNumberGetValue(self.handle, raw.kCFNumberSInt64Type, &value);
        return value;
    }

    pub fn toFloat(self: Number) f64 {
        var value: f64 = 0;
        // False only says a 64-bit integer was rounded; the value is stored.
        _ = raw.CFNumberGetValue(self.handle, raw.kCFNumberDoubleType, &value);
        return value;
    }
};

/// One of the two shared boolean singletons. There is nothing to release.
pub const Boolean = struct {
    handle: *const raw.struct___CFBoolean,

    pub fn typeId() raw.CFTypeID {
        return raw.CFBooleanGetTypeID();
    }

    pub fn of(flag: bool) Boolean {
        return .{ .handle = (if (flag) raw.kCFBooleanTrue else raw.kCFBooleanFalse).? };
    }

    pub fn value(self: Boolean) bool {
        return raw.CFBooleanGetValue(self.handle) != 0;
    }

    pub fn asType(self: Boolean) Type {
        return .{ .handle = self.handle };
    }

    pub inline fn toRaw(self: Boolean) raw.CFBooleanRef {
        return self.handle;
    }
};

/// An ordered collection of `CFTypeRef`. Mostly encountered as a return
/// value -- the window list, the components of a path -- rather than built.
pub const Array = struct {
    handle: *const raw.struct___CFArray,

    pub fn typeId() raw.CFTypeID {
        return raw.CFArrayGetTypeID();
    }

    /// Retains each value, as CoreFoundation's type callbacks do. The
    /// slice is handed straight to CoreFoundation -- `Type` is a single
    /// pointer, so there is nothing to marshal.
    pub fn init(values: []const Type) Error!Array {
        const created = raw.CFArrayCreate(
            default_allocator,
            // R9 exception: this MAY pass a slice of `Type` as C's array of `void *`, because
            // the call takes no other type. `Type` MUST stay an `extern struct` of one pointer.
            @ptrCast(@constCast(values.ptr)),
            @intCast(values.len),
            &raw.kCFTypeArrayCallBacks,
        );
        return .{ .handle = try errors.checkPtr(created) };
    }

    pub fn deinit(self: Array) void {
        raw.CFRelease(self.handle);
    }

    pub fn asType(self: Array) Type {
        return .{ .handle = self.handle };
    }

    pub fn fromRaw(value: raw.CFArrayRef) ?Array {
        return .{ .handle = value orelse return null };
    }

    pub inline fn toRaw(self: Array) raw.CFArrayRef {
        return self.handle;
    }

    pub fn count(self: Array) usize {
        return @intCast(raw.CFArrayGetCount(self.handle));
    }

    /// The element at `index`, borrowed from the array. Null when `index`
    /// is out of range, which is a bounds check CoreFoundation does not do.
    pub fn at(self: Array, index: usize) ?Type {
        if (index >= self.count()) return null;
        return Type.fromRaw(raw.CFArrayGetValueAtIndex(self.handle, @intCast(index)));
    }

    /// Walks the array in order.
    pub fn iterator(self: Array) Iterator {
        return .{ .array = self, .index = 0 };
    }

    pub const Iterator = struct {
        array: Array,
        index: usize,

        pub fn next(self: *Iterator) ?Type {
            if (self.index >= self.array.count()) return null;
            defer self.index += 1;
            return self.array.at(self.index);
        }
    };
};

/// A keyed collection of `CFTypeRef`, which is how every CoreGraphics and
/// ImageIO options bag is spelled.
pub const Dictionary = struct {
    handle: *const raw.struct___CFDictionary,

    pub const Pair = struct {
        key: Type,
        value: Type,
    };

    pub fn typeId() raw.CFTypeID {
        return raw.CFDictionaryGetTypeID();
    }

    /// Retains each key and value. The dictionary is yours; the things you
    /// put in it still need their own `deinit`.
    ///
    /// `allocator` is for the two parallel arrays CoreFoundation wants and
    /// nothing else -- both are freed before this returns, and no Zig
    /// memory reaches CoreFoundation.
    pub fn init(
        allocator: std.mem.Allocator,
        pairs: []const Pair,
    ) CopyError!Dictionary {
        const scratch = try allocator.alloc(raw.CFTypeRef, pairs.len * 2);
        defer allocator.free(scratch);

        const keys = scratch[0..pairs.len];
        const values = scratch[pairs.len..];
        for (pairs, keys, values) |pair, *key_slot, *value_slot| {
            key_slot.* = pair.key.handle;
            value_slot.* = pair.value.handle;
        }

        const created = raw.CFDictionaryCreate(
            default_allocator,
            keys.ptr,
            values.ptr,
            @intCast(pairs.len),
            &raw.kCFTypeDictionaryKeyCallBacks,
            &raw.kCFTypeDictionaryValueCallBacks,
        );
        return .{ .handle = try errors.checkPtr(created) };
    }

    /// A dictionary of a comptime-known number of pairs, built on the
    /// stack. `pairs` is a tuple or array of `Pair`:
    ///
    /// ```zig
    /// const options = try cf.Dictionary.initFixed(.{
    ///     .{ .key = quality_key, .value = quality.asType() },
    /// });
    /// ```
    pub fn initFixed(pairs: anytype) Error!Dictionary {
        // R8 exception: this MAY reflect on `pairs`, because the arrays are on the stack and need a
        // length known at compile time. It MUST read nothing but the number of fields.
        const n = @typeInfo(@TypeOf(pairs)).@"struct".field_names.len;
        var keys: [n]raw.CFTypeRef = undefined;
        var values: [n]raw.CFTypeRef = undefined;

        inline for (pairs, 0..) |pair, i| {
            keys[i] = pair.key.handle;
            values[i] = pair.value.handle;
        }

        const created = raw.CFDictionaryCreate(
            default_allocator,
            &keys,
            &values,
            n,
            &raw.kCFTypeDictionaryKeyCallBacks,
            &raw.kCFTypeDictionaryValueCallBacks,
        );
        return .{ .handle = try errors.checkPtr(created) };
    }

    pub fn deinit(self: Dictionary) void {
        raw.CFRelease(self.handle);
    }

    pub fn asType(self: Dictionary) Type {
        return .{ .handle = self.handle };
    }

    pub fn fromRaw(value: raw.CFDictionaryRef) ?Dictionary {
        return .{ .handle = value orelse return null };
    }

    pub inline fn toRaw(self: Dictionary) raw.CFDictionaryRef {
        return self.handle;
    }

    pub fn count(self: Dictionary) usize {
        return @intCast(raw.CFDictionaryGetCount(self.handle));
    }

    /// The value for `key`, borrowed from the dictionary.
    pub fn get(self: Dictionary, key: Type) ?Type {
        return Type.fromRaw(raw.CFDictionaryGetValue(self.handle, key.handle));
    }

    /// The value for a string key, narrowed to `T` -- `null` when the key
    /// is absent *or* holds something else. This is the shape most reads of
    /// a CoreGraphics dictionary want, and it collapses the three-step
    /// lookup-then-typecheck-then-cast the C version needs.
    pub fn getAs(self: Dictionary, comptime T: type, key: raw.CFStringRef) ?T {
        const found = Type.fromRaw(raw.CFDictionaryGetValue(self.handle, key)) orelse return null;
        return found.as(T);
    }

    /// Shorthand for a numeric entry read as an integer.
    pub fn getInt(self: Dictionary, key: raw.CFStringRef) ?i64 {
        return (self.getAs(Number, key) orelse return null).toInt();
    }

    /// Shorthand for a numeric entry read as a float.
    pub fn getFloat(self: Dictionary, key: raw.CFStringRef) ?f64 {
        return (self.getAs(Number, key) orelse return null).toFloat();
    }

    pub fn getBool(self: Dictionary, key: raw.CFStringRef) ?bool {
        return (self.getAs(Boolean, key) orelse return null).value();
    }

    /// Looks a value up by a plain Zig string key, narrowed to `T`.
    ///
    /// Slower than `getAs`, because CoreFoundation needs a `CFString` to
    /// look up with and one is made and released here. Use it for the
    /// frameworks whose dictionary keys are plain C strings -- IOKit's
    /// are -- and `getAs` where a `CFStringRef` constant already exists.
    pub fn lookup(self: Dictionary, comptime T: type, key: []const u8) Error!?T {
        const cf_key = try String.init(key);
        defer cf_key.deinit();
        return self.getAs(T, cf_key.toRaw());
    }

    pub fn lookupInt(self: Dictionary, key: []const u8) Error!?i64 {
        return (try self.lookup(Number, key) orelse return null).toInt();
    }

    pub fn lookupFloat(self: Dictionary, key: []const u8) Error!?f64 {
        return (try self.lookup(Number, key) orelse return null).toFloat();
    }

    pub fn lookupBool(self: Dictionary, key: []const u8) Error!?bool {
        return (try self.lookup(Boolean, key) orelse return null).value();
    }

    /// A UTF-8 copy of a string entry found by a plain Zig string key.
    // R3 exception: this MAY allocate outside setup, because the length is known only once the
    // string exists. It MUST use only the allocator it is given, and free on every failure.
    pub fn lookupString(
        self: Dictionary,
        allocator: std.mem.Allocator,
        key: []const u8,
    ) CopyError![]u8 {
        const found = try self.lookup(String, key) orelse return Error.Failed;
        return found.toOwnedSlice(allocator);
    }

    /// True when a string entry holds exactly `expected`. This is how
    /// IOKit's enumerated values -- "AC Power", "InternalBattery" -- are
    /// compared without allocating.
    pub fn lookupStringEquals(
        self: Dictionary,
        key: []const u8,
        expected: []const u8,
    ) Error!bool {
        const found = try self.lookup(String, key) orelse return false;
        const wanted = try String.init(expected);
        defer wanted.deinit();
        return raw.CFEqual(found.handle, wanted.handle) != 0;
    }

    /// A UTF-8 copy of a string entry, in memory the caller owns.
    // R3 exception: this MAY allocate outside setup, because the length is known only once the
    // string exists. It MUST use only the allocator it is given, and free on every failure.
    pub fn getString(
        self: Dictionary,
        allocator: std.mem.Allocator,
        key: raw.CFStringRef,
    ) CopyError!?[]u8 {
        const found = self.getAs(String, key) orelse return null;
        return try found.toOwnedSlice(allocator);
    }
};

/// A URL, needed because the file-writing side of ImageIO and the PDF
/// context take one rather than a path.
pub const Url = struct {
    handle: *const raw.struct___CFURL,

    pub fn typeId() raw.CFTypeID {
        return raw.CFURLGetTypeID();
    }

    /// A `file://` URL for a filesystem path, which may be relative.
    pub fn initFilePath(path: []const u8) Error!Url {
        const text = try String.init(path);
        defer text.deinit();

        const created = raw.CFURLCreateWithFileSystemPath(
            default_allocator,
            text.handle,
            raw.kCFURLPOSIXPathStyle,
            0,
        );
        return .{ .handle = try errors.checkPtr(created) };
    }

    pub fn deinit(self: Url) void {
        raw.CFRelease(self.handle);
    }

    pub fn asType(self: Url) Type {
        return .{ .handle = self.handle };
    }

    pub inline fn toRaw(self: Url) raw.CFURLRef {
        return self.handle;
    }
};

/// Tells the main thread that a file descriptor has something to read, such
/// as a pipe that a background thread writes a byte to:
///
/// ```zig
/// const woken = try cf.FileDescriptor.init(pipe_read_end, app, wake);
/// defer woken.deinit();
/// try woken.addToMainRunLoop();
/// woken.listen();
///
/// fn wake(app: *App) void {
///     app.readWhatIsThere();
///     app.woken.listen(); // Each `listen` is good for one call.
/// }
/// ```
///
/// The descriptor stays yours: nothing here reads from it or closes it.
pub const FileDescriptor = struct {
    handle: *raw.struct___CFFileDescriptor,

    /// Watches `fd`, which has to be open, and calls `onReadable(context)` on
    /// the main thread when it can be read. Nothing is called before both
    /// `addToMainRunLoop` and `listen`, in either order.
    ///
    /// `context` is a pointer to one item, which has to live until `deinit`.
    /// So does `fd`: close it after `deinit`, not before.
    // R8 exception: the context MAY be `anytype`, because the caller's state can be any type. It
    // MUST be a pointer to one item, which `cast.checkPointer` checks.
    pub fn init(
        fd: std.posix.fd_t,
        context: anytype,
        comptime onReadable: fn (@TypeOf(context)) void,
    ) Error!FileDescriptor {
        std.debug.assert(fd >= 0);
        const close_on_invalidate = 0;
        const descriptor_context: raw.CFFileDescriptorContext = .{ .info = cast.erase(context) };
        const created = raw.CFFileDescriptorCreate(
            default_allocator,
            fd,
            close_on_invalidate,
            ReadableTrampoline(@TypeOf(context), onReadable).call,
            &descriptor_context,
        );
        const handle = try errors.checkPtr(created);
        std.debug.assert(raw.CFFileDescriptorGetNativeDescriptor(handle) == fd);
        return .{ .handle = handle };
    }

    /// Stops watching, and leaves the descriptor open. Call it on the main
    /// thread. The handler is never called afterwards, even if there was
    /// something to read, so `context` can go and the descriptor can be closed.
    /// The handler can call this itself.
    pub fn deinit(self: FileDescriptor) void {
        // Elsewhere, the handler could be running at this moment.
        std.debug.assert(dispatch.isMainThread());
        raw.CFFileDescriptorInvalidate(self.handle);
        std.debug.assert(raw.CFFileDescriptorIsValid(self.handle) == 0);
        raw.CFRelease(self.handle);
    }

    pub inline fn toRaw(self: FileDescriptor) raw.CFFileDescriptorRef {
        return self.handle;
    }

    /// Has the main run loop call the handler, in the common modes: also
    /// while a window is resized or a menu is open. Call it once.
    pub fn addToMainRunLoop(self: FileDescriptor) Error!void {
        std.debug.assert(raw.CFFileDescriptorIsValid(self.handle) != 0);
        const order = 0;
        const source = try errors.checkPtr(raw.CFFileDescriptorCreateRunLoopSource(
            default_allocator,
            self.handle,
            order,
        ));
        defer raw.CFRelease(source); // The run loop keeps it, until `deinit`.
        raw.CFRunLoopAddSource(raw.CFRunLoopGetMain(), source, raw.kCFRunLoopCommonModes);
    }

    /// Asks for one call of the handler, when there is something to read, or
    /// at once if there already is. CoreFoundation's callbacks fire once: the
    /// handler has to read what is there and call this again to hear of more.
    /// If it leaves something unread, it is called again for that.
    pub fn listen(self: FileDescriptor) void {
        std.debug.assert(raw.CFFileDescriptorIsValid(self.handle) != 0);
        raw.CFFileDescriptorEnableCallBacks(self.handle, raw.kCFFileDescriptorReadCallBack);
    }
};

/// Walks the words, sentences or places to break a line of a string, from its start. It knows the
/// words of languages that put no spaces between them, such as Thai.
///
/// ```zig
/// const tokenizer = try cf.Tokenizer.init(string, .line_break, null);
/// defer tokenizer.deinit();
/// while (tokenizer.next()) |token| {
///     addBreak(token.location + token.length); // A line can break after each.
/// }
/// ```
pub const Tokenizer = struct {
    handle: *raw.struct___CFStringTokenizer,

    /// What each token is.
    pub const Unit = enum {
        /// Without the spaces and punctuation between them.
        word,
        sentence,
        paragraph,
        /// What has to stay on one line, with the spaces after it.
        line_break,
        /// Words, and what is between them too.
        word_boundary,
    };

    /// Part of a string, in UTF-16 units.
    pub const Range = struct { location: usize, length: usize };

    /// For all of `string`, which it keeps. `locale` is an identifier such as `"th"`; null has it
    /// found from the text.
    pub fn init(string: String, unit: Unit, locale: ?[]const u8) Error!Tokenizer {
        const name = if (locale) |identifier| try String.init(identifier) else null;
        defer if (name) |made| made.deinit();
        const region: raw.CFLocaleRef = if (name) |made|
            try errors.checkPtr(raw.CFLocaleCreate(default_allocator, made.toRaw()))
        else
            null;
        defer if (region != null) raw.CFRelease(region);
        const all: raw.CFRange = .{ .location = 0, .length = @intCast(string.length()) };
        const options: raw.CFOptionFlags = switch (unit) {
            .word => raw.kCFStringTokenizerUnitWord,
            .sentence => raw.kCFStringTokenizerUnitSentence,
            .paragraph => raw.kCFStringTokenizerUnitParagraph,
            .line_break => raw.kCFStringTokenizerUnitLineBreak,
            .word_boundary => raw.kCFStringTokenizerUnitWordBoundary,
        };
        const created = raw.CFStringTokenizerCreate(
            default_allocator,
            string.toRaw(),
            all,
            options,
            region,
        );
        return .{ .handle = try errors.checkPtr(created) };
    }

    pub fn deinit(self: Tokenizer) void {
        raw.CFRelease(self.handle);
    }

    pub inline fn toRaw(self: Tokenizer) raw.CFStringTokenizerRef {
        return self.handle;
    }

    /// The next token, or null after the last.
    pub fn next(self: Tokenizer) ?Range {
        const kind = raw.CFStringTokenizerAdvanceToNextToken(self.handle);
        if (kind == raw.kCFStringTokenizerTokenNone) return null;
        const range = raw.CFStringTokenizerGetCurrentTokenRange(self.handle);
        if (range.location == raw.kCFNotFound) return null;
        return .{ .location = @intCast(range.location), .length = @intCast(range.length) };
    }
};

fn ReadableTrampoline(comptime Context: type, comptime onReadable: fn (Context) void) type {
    return struct {
        fn call(
            _: raw.CFFileDescriptorRef,
            kinds: raw.CFOptionFlags,
            context: cast.Context,
        ) callconv(.c) void {
            // `listen` asks for no other kind, and only the main run loop has the source.
            std.debug.assert(kinds == raw.kCFFileDescriptorReadCallBack);
            std.debug.assert(dispatch.isMainThread());
            onReadable(cast.restore(Context, context));
        }
    };
}

test {
    _ = @import("cf_tests.zig");
}

test "a string survives a round trip through CoreFoundation" {
    const text = try String.init("hello, τ world");
    defer text.deinit();

    const copy = try text.toOwnedSlice(std.testing.allocator);
    defer std.testing.allocator.free(copy);

    try std.testing.expectEqualStrings("hello, τ world", copy);
    // Two UTF-16 code units fewer than the UTF-8 byte count, because of τ.
    try std.testing.expectEqual(@as(usize, 14), text.length());
}

fn testCopyTau(allocator: std.mem.Allocator) !void {
    const text = try String.init("τ, copied");
    defer text.deinit();
    allocator.free(try text.toOwnedSlice(allocator));
}

test "copying a string out leaks nothing when any allocation fails" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, testCopyTau, .{});
}

test "an empty string copies to an empty slice" {
    const text = try String.init("");
    defer text.deinit();
    const copy = try text.toOwnedSlice(std.testing.allocator);
    defer std.testing.allocator.free(copy);
    try std.testing.expectEqual(@as(usize, 0), copy.len);
}

test "numbers remember whether they were stored as floats" {
    const whole = try Number.initInt(42);
    defer whole.deinit();
    try std.testing.expect(!whole.isFloat());
    try std.testing.expectEqual(@as(i64, 42), whole.toInt());
    try std.testing.expectEqual(@as(f64, 42), whole.toFloat());

    const fractional = try Number.initFloat(1.5);
    defer fractional.deinit();
    try std.testing.expect(fractional.isFloat());
    try std.testing.expectEqual(@as(f64, 1.5), fractional.toFloat());
}

test "a dictionary narrows its values by type" {
    const key = try String.init("count");
    defer key.deinit();
    const value = try Number.initInt(7);
    defer value.deinit();

    const dict = try Dictionary.init(
        std.testing.allocator,
        &.{.{ .key = key.asType(), .value = value.asType() }},
    );
    defer dict.deinit();

    try std.testing.expectEqual(@as(usize, 1), dict.count());
    try std.testing.expectEqual(@as(i64, 7), dict.getInt(key.toRaw()).?);
    // Present, but not a string -- so `null` rather than a wrong answer.
    try std.testing.expect(dict.getAs(String, key.toRaw()) == null);
}

test "an array bounds-checks where CoreFoundation does not" {
    const first = try Number.initInt(1);
    defer first.deinit();
    const second = try Number.initInt(2);
    defer second.deinit();

    const array = try Array.init(&.{ first.asType(), second.asType() });
    defer array.deinit();

    try std.testing.expectEqual(@as(usize, 2), array.count());
    try std.testing.expect(array.at(5) == null);

    var total: i64 = 0;
    var it = array.iterator();
    while (it.next()) |item| total += item.as(Number).?.toInt();
    try std.testing.expectEqual(@as(i64, 3), total);
}

test "data borrows its bytes from CoreFoundation" {
    const data = try Data.init("png bytes");
    defer data.deinit();
    try std.testing.expectEqualStrings("png bytes", data.bytes());
}

test "counting a value's references" {
    const data = try Data.init("mac-zig");
    defer data.deinit();
    const value = data.asType();
    const before = value.retainCount();
    const again = data.retain();
    try std.testing.expectEqual(before + 1, value.retainCount());
    again.deinit();
    try std.testing.expectEqual(before, value.retainCount());
}
