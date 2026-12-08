//! Korean typed on the 2-set (Dubeolsik) keyboard: its keys type Hangul's
//! letters (jamo, as compatibility jamo: ㄱ, ㅏ), which make syllables (가,
//! 각, 갃) as they are typed, the standard way:
//!
//! * a consonant starts a syllable, or ends the one being made (and two
//!   that go together end it: ㄹ then ㄱ, ㄺ);
//! * a vowel follows the syllable's first consonant, or a vowel it goes
//!   with (ㅗ then ㅏ, ㅘ); after a syllable's last consonant it takes that
//!   consonant (or the second of two) to start the next syllable (각 then
//!   ㅏ: 가가).
//!
//! Backspace takes the last letter back.

const std = @import("std");

/// The syllable being made: its first consonant, vowel and last consonant
/// (compatibility jamo, 0 for none).
pub const Composer = struct {
    initial: u21 = 0,
    medial: u21 = 0,
    final: u21 = 0,
    /// The letters typed for it, in order (so Backspace takes the last
    /// one back), and how many.
    typed: [6]u21 = undefined,
    n: usize = 0,

    pub fn empty(c: *const Composer) bool {
        return c.n == 0;
    }

    /// Adds `jamo`; returns the syllable it finished (to put in), if any.
    pub fn add(c: *Composer, jamo: u21) ?u21 {
        if (isVowel(jamo)) return c.addVowel(jamo);
        return c.addConsonant(jamo);
    }

    fn addConsonant(c: *Composer, j: u21) ?u21 {
        if (c.medial == 0) {
            // No vowel yet: it starts the syllable (what was there, alone,
            // goes in).
            const done = if (c.n > 0) c.syllable() else null;
            c.restart(j, 0);
            return done;
        }
        if (c.final == 0) {
            if (c.initial != 0 and finalIndex(j) != null) {
                c.final = j;
                c.push(j);
                return null;
            }
        } else if (compoundFinal(c.final, j)) |both| {
            c.final = both;
            c.push(j);
            return null;
        }
        const done = c.syllable();
        c.restart(j, 0);
        return done;
    }

    fn addVowel(c: *Composer, v: u21) ?u21 {
        if (c.final != 0) {
            // The last consonant (or the second of two) starts the next
            // syllable, with this vowel.
            const split = splitFinal(c.final);
            c.final = split[0];
            const done = c.syllable();
            c.restart(split[1], v);
            return done;
        }
        if (c.medial != 0) {
            if (compoundVowel(c.medial, v)) |both| {
                c.medial = both;
                c.push(v);
                return null;
            }
            const done = c.syllable();
            c.restart(0, v);
            return done;
        }
        c.medial = v;
        c.push(v);
        return null;
    }

    /// Takes the last letter typed back; whether one was.
    pub fn back(c: *Composer) bool {
        if (c.n == 0) return false;
        const letters = c.typed;
        const n = c.n - 1;
        c.* = .{};
        for (letters[0..n]) |j| _ = c.add(j);
        return true;
    }

    /// What is being made: its syllable (or letter, alone), as UTF-8.
    pub fn text(c: *const Composer, buf: []u8) []const u8 {
        if (c.n == 0) return "";
        const n = std.unicode.utf8Encode(c.syllable(), buf) catch return "";
        return buf[0..n];
    }

    /// The syllable made: one of Hangul's (가), or a letter alone (ㄱ, ㅏ).
    pub fn syllable(c: *const Composer) u21 {
        if (c.initial == 0) return c.medial;
        if (c.medial == 0) return c.initial;
        const l = initialIndex(c.initial).?;
        const v = c.medial - 0x314f;
        const t = if (c.final == 0) 0 else finalIndex(c.final).?;
        return 0xac00 + (@as(u21, l) * 21 + v) * 28 + t;
    }

    fn restart(c: *Composer, initial: u21, medial: u21) void {
        c.* = .{ .initial = initial, .medial = medial };
        if (initial != 0) c.push(initial);
        if (medial != 0) c.push(medial);
    }

    fn push(c: *Composer, j: u21) void {
        if (c.n < c.typed.len) {
            c.typed[c.n] = j;
            c.n += 1;
        }
    }
};

/// Whether a compatibility jamo is a vowel (ㅏ to ㅣ).
pub fn isVowel(j: u21) bool {
    return j >= 0x314f and j <= 0x3163;
}

/// Whether `c` is one of Hangul's letters (compatibility jamo).
pub fn isJamo(c: u21) bool {
    return c >= 0x3131 and c <= 0x3163;
}

/// The consonants that start a syllable, in Unicode's order.
const initials = "ㄱㄲㄴㄷㄸㄹㅁㅂㅃㅅㅆㅇㅈㅉㅊㅋㅌㅍㅎ";
/// The consonants that end one (after none: index 0).
const finals = "ㄱㄲㄳㄴㄵㄶㄷㄹㄺㄻㄼㄽㄾㄿㅀㅁㅂㅄㅅㅆㅇㅈㅊㅋㅌㅍㅎ";

fn indexIn(comptime letters: []const u8, j: u21) ?u8 {
    var it = (std.unicode.Utf8View.init(letters) catch unreachable).iterator();
    var i: u8 = 0;
    while (it.nextCodepoint()) |c| : (i += 1) if (c == j) return i;
    return null;
}

fn initialIndex(j: u21) ?u8 {
    return indexIn(initials, j);
}

fn finalIndex(j: u21) ?u8 {
    return if (indexIn(finals, j)) |i| i + 1 else null;
}

/// Two last consonants that go together: ㄱ and ㅅ, ㄳ.
const compound_finals = [_][3]u21{
    .{ 'ㄱ', 'ㅅ', 'ㄳ' }, .{ 'ㄴ', 'ㅈ', 'ㄵ' }, .{ 'ㄴ', 'ㅎ', 'ㄶ' }, .{ 'ㄹ', 'ㄱ', 'ㄺ' },
    .{ 'ㄹ', 'ㅁ', 'ㄻ' }, .{ 'ㄹ', 'ㅂ', 'ㄼ' }, .{ 'ㄹ', 'ㅅ', 'ㄽ' }, .{ 'ㄹ', 'ㅌ', 'ㄾ' },
    .{ 'ㄹ', 'ㅍ', 'ㄿ' }, .{ 'ㄹ', 'ㅎ', 'ㅀ' }, .{ 'ㅂ', 'ㅅ', 'ㅄ' },
};

fn compoundFinal(a: u21, b: u21) ?u21 {
    for (compound_finals) |f| if (f[0] == a and f[1] == b) return f[2];
    return null;
}

/// A last consonant split for a vowel after it: what stays, and what
/// starts the next syllable (ㄺ: ㄹ and ㄱ; ㄱ: none and ㄱ).
fn splitFinal(f: u21) [2]u21 {
    for (compound_finals) |c| if (c[2] == f) return .{ c[0], c[1] };
    return .{ 0, f };
}

/// Two vowels that go together: ㅗ and ㅏ, ㅘ.
fn compoundVowel(a: u21, b: u21) ?u21 {
    const vowels = [_][3]u21{
        .{ 'ㅗ', 'ㅏ', 'ㅘ' }, .{ 'ㅗ', 'ㅐ', 'ㅙ' }, .{ 'ㅗ', 'ㅣ', 'ㅚ' }, .{ 'ㅜ', 'ㅓ', 'ㅝ' },
        .{ 'ㅜ', 'ㅔ', 'ㅞ' }, .{ 'ㅜ', 'ㅣ', 'ㅟ' }, .{ 'ㅡ', 'ㅣ', 'ㅢ' },
    };
    for (vowels) |v| if (v[0] == a and v[1] == b) return v[2];
    return null;
}

const testing = std.testing;

/// What typing `letters` puts in, and what it is still making.
fn typeAll(letters: []const u8, out: []u8) []const u8 {
    var c: Composer = .{};
    var n: usize = 0;
    var it = (std.unicode.Utf8View.init(letters) catch unreachable).iterator();
    while (it.nextCodepoint()) |j| if (c.add(j)) |done| {
        n += std.unicode.utf8Encode(done, out[n..]) catch unreachable;
    };
    var buf: [4]u8 = undefined;
    const rest = c.text(&buf);
    @memcpy(out[n..][0..rest.len], rest);
    return out[0 .. n + rest.len];
}

test "letters make syllables as they are typed" {
    var out: [64]u8 = undefined;
    try testing.expectEqualStrings("한국어", typeAll("ㅎㅏㄴㄱㅜㄱㅇㅓ", &out));
    try testing.expectEqualStrings("안녕하세요", typeAll("ㅇㅏㄴㄴㅕㅇㅎㅏㅅㅔㅇㅛ", &out));
    // A last consonant goes to the next syllable before a vowel.
    try testing.expectEqualStrings("가가", typeAll("ㄱㅏㄱㅏ", &out));
    // Two last consonants together, and split by a vowel.
    try testing.expectEqualStrings("닭", typeAll("ㄷㅏㄹㄱ", &out));
    try testing.expectEqualStrings("달가", typeAll("ㄷㅏㄹㄱㅏ", &out));
    // Two vowels together.
    try testing.expectEqualStrings("과", typeAll("ㄱㅗㅏ", &out));
    try testing.expectEqualStrings("의사", typeAll("ㅇㅡㅣㅅㅏ", &out));
    // Letters alone stay letters.
    try testing.expectEqualStrings("ㄱㄴ", typeAll("ㄱㄴ", &out));
    try testing.expectEqualStrings("ㅏㅏ", typeAll("ㅏㅏ", &out));
    // ㄸ cannot end a syllable: it starts the next.
    try testing.expectEqualStrings("가ㄸ", typeAll("ㄱㅏㄸ", &out));
}

test "Backspace takes the last letter back" {
    var c: Composer = .{};
    var it = (std.unicode.Utf8View.init("ㄷㅏㄹㄱ") catch unreachable).iterator();
    while (it.nextCodepoint()) |j| _ = c.add(j);
    var buf: [4]u8 = undefined;
    try testing.expectEqualStrings("닭", c.text(&buf));
    try testing.expect(c.back());
    try testing.expectEqualStrings("달", c.text(&buf));
    try testing.expect(c.back());
    try testing.expectEqualStrings("다", c.text(&buf));
    try testing.expect(c.back());
    try testing.expect(c.back());
    try testing.expect(c.empty());
    try testing.expect(!c.back());
}
