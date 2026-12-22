//! Spelling, by the system's own dictionaries.
//!
//! Every document's tag is the test's own, and nothing is learned: a word that the checker learns
//! goes into the user's dictionary, for every program.

const std = @import("std");
const objc = @import("../objc/objc.zig");
const foundation = @import("../foundation/foundation.zig");
const dispatch = @import("../dispatch/dispatch.zig");
const appkit = @import("appkit.zig");

const String = foundation.String;
const Checker = appkit.SpellChecker;
const Result = foundation.all.TextCheckingResult;
const Results = foundation.Array(Result);

// Names of the SDK's that are too long for a line with anything else on it.
const findMisspelled = Checker
    .checkSpellingOfStringStartingAtLanguageWrapInSpellDocumentWithTagWordCount;
const complete = Checker
    .completionsForPartialWordRangeInStringLanguageInSpellDocumentWithTag;
const checkKinds = Checker
    .checkStringRangeTypesOptionsInSpellDocumentWithTagOrthographyWordCount;
const requestCheck = Checker
    .requestCheckingOfStringRangeTypesOptionsInSpellDocumentWithTagCompletionHandler;

/// Ranges are in UTF-16 units: the emoji is two, so the word starts at 9.
const text = "I like \u{1F600}tehh cat, and the dog.";
const wrong: objc.Range = .{ .location = 9, .length = 4 };

test "a misspelled word is found by its place in UTF-16, and guesses are offered" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    const checker = Checker.sharedSpellChecker();
    const tag = Checker.uniqueSpellDocumentTag();
    defer checker.closeSpellDocumentWithTag(tag);
    try std.testing.expect(tag != Checker.uniqueSpellDocumentTag());
    const string = String.literal(text);
    const english = String.literal("en");
    var words: objc.Integer = 0;
    const found = findMisspelled(
        checker,
        string,
        0,
        english,
        false,
        tag,
        &words,
    );
    try std.testing.expectEqual(wrong, found);
    const guesses = checker.guessesForWordRangeInStringLanguageInSpellDocumentWithTag(
        found,
        string,
        english,
        tag,
    ).?; // There are some for a word this close to one.
    try std.testing.expect(guesses.count() > 0);

    checker.ignoreWordInSpellDocumentWithTag(.literal("tehh"), tag);
    const ignored = checker.ignoredWordsInSpellDocumentWithTag(tag).?; // It was just given one.
    try std.testing.expect(ignored.contains(.literal("tehh")));
    const after = findMisspelled(
        checker,
        string,
        0,
        english,
        false,
        tag,
        null,
    );
    try std.testing.expect(!after.found());
}

test "a part of a word is completed" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    const checker = Checker.sharedSpellChecker();
    // Once, the first request that this Mac had was answered without the word, and every one after
    // it with. The spelling service had probably just started, so it is given two seconds.
    const completed = for (0..100) |_| {
        const completions = complete(
            checker,
            .{ .location = 0, .length = 7 },
            .literal("elephan"),
            .literal("en"),
            0,
        );
        if (completions) |words| if (words.contains(.literal("elephant"))) break true;
        const loop = foundation.all.RunLoop.currentRunLoop();
        loop.runUntilDate(.dateWithTimeIntervalSinceNow(0.02));
    } else false;
    try std.testing.expect(completed);
    try std.testing.expect(checker.availableLanguages().count() > 0);
    const three = String.literal("one two three");
    try std.testing.expectEqual(3, checker.countWordsInStringLanguage(three, null));
}

const wanted: foundation.all.TextCheckingType = .{
    .orthography = true,
    .spelling = true,
    .link = true,
};

fn wholeOf(string: String) objc.Range {
    return .{ .location = 0, .length = string.length() };
}

test "a check of several kinds says of each result what it is" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    const checker = Checker.sharedSpellChecker();
    const string = String.literal(
        "This sentence has a mispeling, and is at https://example.com too.",
    );
    var words: objc.Integer = 0;
    const results = checkKinds(
        checker,
        string,
        wholeOf(string),
        wanted,
        null,
        0,
        null,
        &words,
    );
    try std.testing.expect(words >= 9);
    var kinds: foundation.all.TextCheckingType = .{};
    for (0..results.count()) |index| {
        const result = results.at(index).?; // It is less than the count.
        const kind = result.resultType();
        if (kind.spelling) {
            kinds.spelling = true;
            try std.testing.expectEqual(objc.Range{ .location = 20, .length = 9 }, result.range());
        } else if (kind.link) {
            kinds.link = true;
            const host = result.url().?.all().host().?; // It is a whole URL.
            try std.testing.expect(host.eql(.literal("example.com")));
        } else if (kind.orthography) {
            kinds.orthography = true;
            const orthography = result.orthography().?; // Which this kind has.
            try std.testing.expect(orthography.dominantScript().eql(.literal("Latn")));
            try std.testing.expect(orthography.dominantLanguage().eql(.literal("en")));
        }
    }
    try std.testing.expectEqual(wanted, kinds);
}

/// What the handler found, which may run on any thread.
const Answer = struct {
    done: dispatch.Semaphore,
    sequence: objc.Integer = -1,
    misspelled: objc.Range = .{ .location = 0, .length = 0 },
};

const Handler = objc.Block(
    struct { answer: *Answer },
    fn (objc.Integer, Results, foundation.all.Orthography, objc.Integer) void,
);

fn answerWith(
    captures: *const Handler.Captures,
    sequence: objc.Integer,
    results: Results,
    _: foundation.all.Orthography,
    _: objc.Integer,
) void {
    const answer = captures.answer;
    answer.sequence = sequence;
    if (results.first()) |result| answer.misspelled = result.range();
    answer.done.signal();
}

test "a check in the background answers with the number that asking gave" {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    const checker = Checker.sharedSpellChecker();
    var answer: Answer = .{ .done = .init(0) };
    defer answer.done.deinit();
    var handler = Handler.init(.{ .answer = &answer }, answerWith);
    const string = String.literal(text);
    const sequence = requestCheck(
        checker,
        string,
        wholeOf(string),
        .{ .spelling = true },
        null,
        0,
        handler.ref(),
    );
    const loop = foundation.all.RunLoop.currentRunLoop();
    const done = for (0..1000) |_| {
        if (answer.done.wait(0.01)) break true;
        loop.runUntilDate(.dateWithTimeIntervalSinceNow(0.01));
    } else false;
    try std.testing.expect(done);
    try std.testing.expectEqual(sequence, answer.sequence);
    try std.testing.expectEqual(wrong, answer.misspelled);
}

/// Never called, since the first two would change the user's dictionary and the others would show
/// something.
fn teachAndShow(checker: Checker, view: appkit.View) void {
    checker.learnWord(.literal("tehh"));
    checker.recordResponseToCorrectionForWordLanguageInSpellDocumentWithTag(
        .rejected,
        .literal("the"),
        .literal("tehh"),
        null,
        0,
    );
    checker.dismissCorrectionIndicatorForView(view);
    std.debug.assert(checker.hasLearnedWord(.literal("tehh")));
}

test "what the user would notice compiles" {
    std.mem.doNotOptimizeAway(&teachAndShow);
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    const word = String.literal("mac-zig-never-taught");
    try std.testing.expect(!Checker.sharedSpellChecker().hasLearnedWord(word));
}
