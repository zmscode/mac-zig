//! Power sources: battery charge, whether the machine is on mains, and how
//! long it has left.
//!
//! In C this is `IOPSCopyPowerSourcesInfo` returning an opaque blob, then
//! `IOPSCopyPowerSourcesList` turning it into a `CFArray` of opaque
//! handles, then `IOPSGetPowerSourceDescription` turning each of those back
//! into a `CFDictionary` — whose keys are plain C strings that have to be
//! wrapped in `CFString`s before they can be looked up, and whose values
//! are `CFNumber`s and `CFBoolean`s that have to be unboxed one at a time.
//!
//! Here it is one call returning plain structs:
//!
//! ```zig
//! const state = try mac.iokit.power.snapshot(allocator);
//! defer state.deinit(allocator);
//!
//! if (state.battery()) |b| std.debug.print("{d}%\n", .{b.percent});
//! ```
//!
//! Nothing here needs a permission, and nothing here fails on a desktop
//! with no battery -- the source list is simply empty.
//!
//! R5 exception: a function MAY have no assertion, because most of them only convert their
//! arguments and call Apple's API. What comes back is outside data, so it MUST be handled as
//! an error or a null, not asserted. A function with a contract of its own MUST assert it.

const std = @import("std");
const raw = @import("mac_raw");
const errors = @import("../errors.zig");
const cf = @import("../cf.zig");

const Error = errors.Error;
const CopyError = errors.CopyError;

/// What is powering the machine.
pub const State = enum {
    /// Running on mains.
    ac,
    /// Running on battery.
    battery,
    /// A source that is present but not supplying anything.
    off_line,
    /// A value IOKit reported that this binding does not name.
    unknown,
};

/// What kind of power source it is.
pub const Kind = enum {
    internal_battery,
    ups,
    unknown,
};

/// How close to empty the system thinks it is.
pub const WarningLevel = enum(i32) {
    none = 1,
    early = 2,
    final = 3,
    _,
};

/// One power source -- normally the internal battery, and on a desktop
/// normally none at all.
pub const Source = struct {
    /// The source's name, such as `"InternalBattery-0"`. Owned by the
    /// `Snapshot` it came from.
    name: []const u8,
    kind: Kind,
    state: State,
    is_present: bool,
    is_charging: bool,

    /// Charge as a percentage, 0 to 100.
    percent: u8,
    /// The raw capacity numbers the percentage is derived from. Their unit
    /// is whatever the source reports -- usually percent, so
    /// `max_capacity` is usually 100 rather than a milliamp-hour figure.
    current_capacity: i64,
    max_capacity: i64,

    /// Minutes until empty, or null while the system is still estimating
    /// or the source is charging.
    time_to_empty: ?u32,
    /// Minutes until full, or null while estimating or discharging.
    time_to_full: ?u32,

    /// The source's own assessment: `"Good"`, `"Fair"`, `"Poor"`. Null
    /// when it does not report one. Owned by the `Snapshot`.
    health: ?[]const u8,
};

/// Everything the system knows about power right now.
pub const Snapshot = struct {
    sources: []const Source,
    /// What is currently powering the machine, which is reported
    /// separately from any individual source.
    providing: State,

    pub fn deinit(self: Snapshot, allocator: std.mem.Allocator) void {
        for (self.sources) |source| freeStrings(allocator, source);
        allocator.free(self.sources);
    }

    /// The internal battery, if this machine has one.
    pub fn battery(self: Snapshot) ?Source {
        for (self.sources) |source| {
            if (source.kind == .internal_battery) return source;
        }
        return null;
    }

    /// True when the machine is running off its own battery.
    pub fn onBattery(self: Snapshot) bool {
        return self.providing == .battery;
    }
};

/// Reads the current power state.
///
/// On a machine with no battery this returns a snapshot with no sources and
/// `providing` of `.ac`, rather than failing.
// R3 exception: this MAY allocate outside setup, because only the system knows how many sources
// there are. It MUST use only the allocator it is given, and free on every failure.
pub fn snapshot(allocator: std.mem.Allocator) CopyError!Snapshot {
    const blob = raw.IOPSCopyPowerSourcesInfo();
    const checked_blob = try errors.checkPtr(blob);
    defer raw.CFRelease(checked_blob);

    const providing = providingState(checked_blob);

    const list_ref = raw.IOPSCopyPowerSourcesList(checked_blob);
    const list: cf.Array = .{ .handle = try errors.checkPtr(list_ref) };
    defer list.deinit();

    var sources: std.ArrayList(Source) = .empty;
    errdefer deinitSources(allocator, &sources);
    // Room for every entry, so that a parsed source always has a place to go.
    try sources.ensureTotalCapacityPrecise(allocator, list.count());

    var it = list.iterator();
    while (it.next()) |entry| {
        // The description is borrowed from the blob, not copied, so there
        // is nothing to release here.
        const description = cf.Dictionary.fromRaw(
            raw.IOPSGetPowerSourceDescription(checked_blob, entry.toRaw()),
        ) orelse continue;

        sources.appendAssumeCapacity(try parse(allocator, description));
    }

    return .{
        .sources = try sources.toOwnedSlice(allocator),
        .providing = providing,
    };
}

// R3 exception: this MAY take an allocator outside setup, because it frees what `snapshot`
// allocated, with the allocator `snapshot` was given. It MUST free nothing else.
fn freeStrings(allocator: std.mem.Allocator, source: Source) void {
    allocator.free(source.name);
    if (source.health) |h| allocator.free(h);
}

/// Frees a list that is still being built, with the strings in it.
fn deinitSources(allocator: std.mem.Allocator, sources: *std.ArrayList(Source)) void {
    for (sources.items) |source| freeStrings(allocator, source);
    sources.deinit(allocator);
}

/// The source's own assessment, or null when it reports none.
// R3 exception: this MAY take an allocator outside setup, because it is part of `snapshot`, which
// copies out a result whose length only the system knows. It MUST free on every failure.
fn healthOf(allocator: std.mem.Allocator, description: cf.Dictionary) CopyError!?[]const u8 {
    const reported = try description.lookup(
        cf.String,
        raw.kIOPSBatteryHealthKey,
    ) orelse return null;
    return try reported.toOwnedSlice(allocator);
}

fn kindOf(description: cf.Dictionary) Error!Kind {
    if (try description.lookupStringEquals(raw.kIOPSTypeKey, raw.kIOPSInternalBatteryType)) {
        return .internal_battery;
    }
    if (try description.lookupStringEquals(raw.kIOPSTypeKey, raw.kIOPSUPSType)) return .ups;
    return .unknown;
}

// R3 exception: this MAY take an allocator outside setup, because it is part of `snapshot`, which
// copies out a result whose length only the system knows. It MUST free on every failure.
fn parse(allocator: std.mem.Allocator, description: cf.Dictionary) CopyError!Source {
    // The strings come last, so that nothing after `name` but `health` can fail.
    const kind = try kindOf(description);
    const is_present = try description.lookupBool(raw.kIOPSIsPresentKey) orelse false;
    const to_empty = try description.lookupInt(raw.kIOPSTimeToEmptyKey);
    const to_full = try description.lookupInt(raw.kIOPSTimeToFullChargeKey);

    const current = try description.lookupInt(raw.kIOPSCurrentCapacityKey) orelse 0;
    const max = try description.lookupInt(raw.kIOPSMaxCapacityKey) orelse 0;

    const is_charging = try description.lookupBool(raw.kIOPSIsChargingKey) orelse false;
    const state = try sourceState(description);

    const name = try description.lookupString(allocator, raw.kIOPSNameKey);
    errdefer allocator.free(name);
    const health = try healthOf(allocator, description);

    return .{
        .name = name,
        .kind = kind,
        .state = state,
        .is_present = is_present,
        .is_charging = is_charging,
        .percent = percentOf(current, max),
        .current_capacity = current,
        .max_capacity = max,
        // IOKit reports -1 for "still working it out", and reports the
        // irrelevant half of the pair as 0 rather than omitting it -- a
        // machine on mains reports a time-to-empty of 0, which is not an
        // estimate that it is about to die. So each one is only taken when
        // the source is actually doing the thing it measures.
        .time_to_empty = positiveMinutes(to_empty, state == .battery),
        .time_to_full = positiveMinutes(to_full, is_charging),
        .health = health,
    };
}

fn percentOf(current: i64, max: i64) u8 {
    if (max <= 0) return 0;
    // Wider than the inputs, which come from a driver and could be anything.
    const ratio = @divTrunc(@as(i128, current) * 100, max);
    return @intCast(std.math.clamp(ratio, 0, 100));
}

fn positiveMinutes(value: ?i64, relevant: bool) ?u32 {
    if (!relevant) return null;
    const minutes = value orelse return null;
    // -1 is IOKit's "still estimating"; 0 is what it reports for the half
    // of the pair that does not apply.
    if (minutes <= 0) return null;
    return std.math.cast(u32, minutes);
}

fn sourceState(description: cf.Dictionary) Error!State {
    if (try description.lookupStringEquals(raw.kIOPSPowerSourceStateKey, raw.kIOPSACPowerValue)) {
        return .ac;
    }
    const key = raw.kIOPSPowerSourceStateKey;
    if (try description.lookupStringEquals(key, raw.kIOPSBatteryPowerValue)) return .battery;
    if (try description.lookupStringEquals(raw.kIOPSPowerSourceStateKey, raw.kIOPSOffLineValue)) {
        return .off_line;
    }
    return .unknown;
}

// R9 exception: `blob` MAY be untyped, because IOKit's power-source blob is a `CFTypeRef`
// with no type of its own. It MUST come from `IOPSCopyPowerSourcesInfo`.
fn providingState(blob: *const anyopaque) State {
    const reported = cf.String.fromRaw(raw.IOPSGetProvidingPowerSourceType(blob)) orelse
        return .unknown;

    inline for (.{
        .{ raw.kIOPSACPowerValue, State.ac },
        .{ raw.kIOPSBatteryPowerValue, State.battery },
        .{ raw.kIOPSOffLineValue, State.off_line },
    }) |pair| {
        // Only out of memory, when there is no answer to give.
        const candidate = cf.String.init(pair[0]) catch return .unknown;
        defer candidate.deinit();
        if (raw.CFEqual(reported.handle, candidate.handle) != 0) return pair[1];
    }
    return .unknown;
}

/// Minutes of battery left, or null when the system is still estimating or
/// the machine is on mains.
///
/// Cheaper than a full `snapshot` -- no allocation, one call -- and this is
/// the number a status bar wants.
pub fn timeRemaining() ?u32 {
    return wholeMinutes(raw.IOPSGetTimeRemainingEstimate());
}

fn wholeMinutes(seconds: f64) ?u32 {
    // -1 is "still estimating", -2 is "unlimited", meaning on mains.
    if (std.math.isNan(seconds) or seconds < 0) return null;
    return std.math.lossyCast(u32, seconds / 60);
}

/// How close to empty the system thinks it is. This is what drives the
/// low-battery notifications, so it is the right thing to react to rather
/// than a percentage threshold of your own.
pub fn warningLevel() WarningLevel {
    return @fromBackingInt(@intCast(raw.IOPSGetBatteryWarningLevel()));
}

test "a snapshot reads without a permission and without a battery" {
    const state = try snapshot(std.testing.allocator);
    defer state.deinit(std.testing.allocator);

    // A desktop legitimately has no sources at all.
    try std.testing.expect(state.providing != .unknown);

    for (state.sources) |source| {
        try std.testing.expect(source.name.len > 0);
        try std.testing.expect(source.percent <= 100);
        // A source cannot be counting down to both empty and full.
        try std.testing.expect(source.time_to_empty == null or source.time_to_full == null);
    }
}

test "the internal battery, when there is one, is consistent with the whole" {
    const state = try snapshot(std.testing.allocator);
    defer state.deinit(std.testing.allocator);

    const b = state.battery() orelse return;

    try std.testing.expectEqual(Kind.internal_battery, b.kind);
    try std.testing.expect(b.max_capacity > 0);
    try std.testing.expectEqual(percentOf(b.current_capacity, b.max_capacity), b.percent);

    // Charging and running on battery are mutually exclusive.
    if (b.is_charging) try std.testing.expect(state.providing != .battery);
}

test "the cheap reads agree with the snapshot" {
    const state = try snapshot(std.testing.allocator);
    defer state.deinit(std.testing.allocator);

    // On mains the estimate is "unlimited", which is null here.
    if (state.providing == .ac) try std.testing.expect(timeRemaining() == null);

    // The warning level is only meaningful with a battery present.
    const level = warningLevel();
    if (state.battery() == null) try std.testing.expectEqual(WarningLevel.none, level);
}

test "percent is clamped and safe at zero capacity" {
    try std.testing.expectEqual(@as(u8, 0), percentOf(50, 0));
    try std.testing.expectEqual(@as(u8, 50), percentOf(50, 100));
    try std.testing.expectEqual(@as(u8, 100), percentOf(200, 100));
    // Nothing a driver could report overflows.
    const huge = std.math.maxInt(i64);
    try std.testing.expectEqual(@as(u8, 100), percentOf(huge, huge));
    try std.testing.expectEqual(@as(u8, 0), percentOf(std.math.minInt(i64), 1));
}

test "an irrelevant, unknown or zero time estimate becomes null" {
    // -1 is "still estimating".
    try std.testing.expect(positiveMinutes(-1, true) == null);
    // 0 is what IOKit reports for the half of the pair that does not
    // apply -- a machine on mains is not zero minutes from empty.
    try std.testing.expect(positiveMinutes(0, true) == null);
    try std.testing.expect(positiveMinutes(90, false) == null);
    try std.testing.expectEqual(@as(u32, 90), positiveMinutes(90, true).?);
    // One past what a u32 holds is not an estimate either.
    try std.testing.expect(positiveMinutes(std.math.maxInt(u32) + 1, true) == null);
}

test "an estimate in seconds becomes whole minutes, whatever it is" {
    try std.testing.expect(wholeMinutes(-1) == null);
    try std.testing.expect(wholeMinutes(-2) == null);
    try std.testing.expect(wholeMinutes(std.math.nan(f64)) == null);
    try std.testing.expectEqual(@as(?u32, 1), wholeMinutes(119));
    try std.testing.expectEqual(@as(?u32, std.math.maxInt(u32)), wholeMinutes(std.math.inf(f64)));
}

fn testParseAndFree(allocator: std.mem.Allocator, description: cf.Dictionary) !void {
    freeStrings(allocator, try parse(allocator, description));
}

test "parsing a source leaks nothing when any allocation fails" {
    const name_key = try cf.String.init(raw.kIOPSNameKey);
    defer name_key.deinit();
    const health_key = try cf.String.init(raw.kIOPSBatteryHealthKey);
    defer health_key.deinit();
    const good = try cf.String.init("Good");
    defer good.deinit();
    const description = try cf.Dictionary.initFixed(.{
        .{ .key = name_key.asType(), .value = good.asType() },
        .{ .key = health_key.asType(), .value = good.asType() },
    });
    defer description.deinit();
    try std.testing.checkAllAllocationFailures(
        std.testing.allocator,
        testParseAndFree,
        .{description},
    );

    const source = try parse(std.testing.allocator, description);
    defer freeStrings(std.testing.allocator, source);
    try std.testing.expectEqualStrings("Good", source.health.?);
}
