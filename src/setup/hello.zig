//! Setup's first page: "Hello" in every language, before anyone has said
//! which one they speak. The words fade in, the most spoken first, spread
//! evenly (but not in a grid) over the whole screen, all the same size. Then
//! an outline fades in and out around each in turn, to show they can be
//! picked (there is no language yet to say so in).
//!
//! Picked, the other words fade away, and the word moves up to where every
//! page's title is, turning (fading) into this page's: "Language".
//! The languages it is "hello" in are listed in the middle (all its
//! places: English in the United States, the United Kingdom and so on, the
//! most spoken first; and any other language with the same word), the
//! first chosen: the language, used at once (the title and buttons are in
//! it). Choosing another changes it; Next goes on with it, and Back to
//! the words. The buttons are where every page's are.
//!
//! Everything moves by the time since it started (or since a word was
//! picked, or Back pressed), so the page is made again each frame
//! while anything moves: faded with `kete.Opacity`, placed (in proportion
//! to the screen) with `kete.Place`.

const std = @import("std");
const kete = @import("kete");
const locale = @import("locale");

const Language = locale.Language;
const parts = @import("parts.zig");

/// A word, and the languages it is "hello" in, the most spoken first.
pub const Word = struct {
    text: []const u8,
    languages: []const Language,
};

/// The words, the most spoken first: each language's "hello", languages
/// sharing one together.
pub const words: []const Word = blk: {
    @setEvalBranchQuota(20000);
    var out: []const Word = &.{};
    for (Language.by_speakers) |l| {
        const seen = for (out) |w| {
            if (std.mem.eql(u8, w.text, l.hello())) break true;
        } else false;
        if (seen) continue;
        var langs: []const Language = &.{};
        for (Language.by_speakers) |m| if (std.mem.eql(u8, m.hello(), l.hello())) {
            langs = langs ++ .{m};
        };
        out = out ++ .{Word{ .text = l.hello(), .languages = langs }};
    }
    break :blk out;
};

pub const max_words = 36;

/// How much wider than tall the screen is, about (the words are spread
/// over it, as it shows them).
const wide = 1.6;

/// How far apart the words are at least, as they look (a screen's height
/// is 1).
const min_apart = 0.15;

/// When things happen (ns).
const fade_in_after: u64 = 400 * std.time.ns_per_ms;
/// Between one word starting to fade in and the next.
const fade_in_step: u64 = 450 * std.time.ns_per_ms;
const fade_in_ns: u64 = 900 * std.time.ns_per_ms;
/// After the last word is in, the outline starts; each word's turn.
const hint_after: u64 = 600 * std.time.ns_per_ms;
const hint_turn_ns: u64 = 2400 * std.time.ns_per_ms;
/// A word picked moving to the top (and back), the others fading.
const move_ns: u64 = 600 * std.time.ns_per_ms;
/// The list fading in, after the word starts moving.
const list_after: u64 = 450 * std.time.ns_per_ms;
const list_fade_ns: u64 = 500 * std.time.ns_per_ms;

/// Where the word picked goes: where the title is (across the middle, at
/// the top, `parts.title_middle` down).
const top: [2]f32 = .{ 0.5, 0 };
const top_offset: kete.Point = .{ 0, parts.title_middle };

/// As big as the title it turns into.
const word_size = parts.title_size;

pub const State = struct {
    /// Each word's place: across and down, 0 to 1.
    places: [max_words][2]f32 = undefined,
    /// When the words started fading in (null: not yet made).
    start_ns: ?u64 = null,
    /// The word picked, if one is; and which of its languages is chosen.
    chosen: ?usize = null,
    selected: usize = 0,
    /// The word last picked, going back to its place (after the arrow).
    returning: ?usize = null,
    /// When the last was picked, or the arrow pressed.
    changed_ns: u64 = 0,

    /// Places the words evenly (in rows as full as each other, as many to
    /// a row as suit a wide screen), each a little off its place, and
    /// which word is where shuffled.
    fn place(st: *State, seed: u64) void {
        var prng: std.Random.DefaultPrng = .init(seed);
        const r = prng.random();
        const n = words.len;
        var spots: [max_words][2]f32 = undefined;
        var rows: [max_words]usize = undefined;
        // About as many across as down, on a screen 1.6 times as wide: as
        // few rows as hold the words c to a row, each as full as the
        // others, the rows with one more every other row first.
        const c: usize = @max(3, @as(usize, @intFromFloat(@ceil(@sqrt(@as(f32, @floatFromInt(n)) * wide)))));
        const n_rows = (n + c - 1) / c;
        for (rows[0..n_rows]) |*count| count.* = n / n_rows;
        var extra = n % n_rows;
        for ([_]usize{ 0, 1 }) |parity| {
            var row = parity;
            while (row < n_rows and extra > 0) : (row += 2) {
                rows[row] += 1;
                extra -= 1;
            }
        }
        var k: usize = 0;
        for (rows[0..n_rows], 0..) |count, row| {
            for (0..count) |i| {
                // Within the middle of the screen, each a little off its
                // place: by up to a sixth of the space between them, or
                // less if that would bring two too close.
                const step: [2]f32 = .{ 0.84 / @as(f32, @floatFromInt(count)), 0.84 / @as(f32, @floatFromInt(n_rows)) };
                const nudge: [2]f32 = .{
                    @max(0, @min(1.0 / 6.0, 0.9 * (1 - min_apart / (step[0] * wide)))),
                    @max(0, @min(1.0 / 6.0, 0.9 * (1 - min_apart / step[1]))),
                };
                const across = (@as(f32, @floatFromInt(i)) + 0.5) * step[0];
                const down = (@as(f32, @floatFromInt(row)) + 0.5) * step[1];
                spots[k] = .{ 0.08 + across + (r.float(f32) - 0.5) * step[0] * nudge[0], 0.08 + down + (r.float(f32) - 0.5) * step[1] * nudge[1] };
                k += 1;
            }
        }
        r.shuffle([2]f32, spots[0..n]);
        @memcpy(st.places[0..n], spots[0..n]);
    }

    fn pick(st: *State, i: usize, now: u64) void {
        st.chosen = i;
        st.selected = 0;
        st.returning = null;
        st.changed_ns = now;
    }

    fn back(st: *State, now: u64) void {
        st.returning = st.chosen;
        st.chosen = null;
        st.changed_ns = now;
    }
};

/// The page, filling the window.
pub const Page = struct {
    state: *State,
    /// A language chosen (the first of a word's, as it is picked; then any
    /// of them).
    on_select: ?kete.ValueCallback(Language) = null,
    /// Next: on with the language chosen.
    on_next: ?kete.Callback = null,

    pub fn build(self: *const Page, cx: *kete.BuildContext) kete.Widget {
        const st = self.state;
        const now = cx.now();
        const a = cx.arena;
        const t = cx.theme();
        if (st.start_ns == null) {
            st.start_ns = now;
            st.place(now);
        }
        const since = now -| st.start_ns.?;
        const since_change = now -| st.changed_ns;
        const moving = clamp01(ratio(since_change, move_ns));
        const eased = kete.Easing.outCubic.lerp(@as(f32, 0), 1, moving);
        const all_in = fade_in_after + fade_in_step * @as(u64, words.len) + fade_in_ns;
        var busy = since < all_in or since_change < move_ns + list_after + list_fade_ns;

        // The outline's turn: which word, and how strongly.
        var hint_word: ?usize = null;
        var hint_alpha: f32 = 0;
        const hint_from = fade_in_after + fade_in_step * @as(u64, words.len) + hint_after;
        if (st.chosen == null and st.returning == null and since >= hint_from) {
            const into = since - hint_from;
            hint_word = @intCast((into / hint_turn_ns) % @as(u64, words.len));
            const phase = ratio(into % hint_turn_ns, hint_turn_ns);
            hint_alpha = if (phase < 0.3) phase / 0.3 else if (phase < 0.65) 1 else if (phase < 0.95) (0.95 - phase) / 0.3 else 0;
            hint_alpha = kete.Easing.inOutSine.lerp(@as(f32, 0), 1, clamp01(hint_alpha));
            busy = true;
        }
        if (st.returning != null and since_change >= move_ns) st.returning = null;

        var layers: std.ArrayList(kete.Widget) = .empty;
        for (words, 0..) |w, i| {
            // Fading in, the most spoken first.
            var alpha = clamp01(ratio(since -| (fade_in_after + fade_in_step * @as(u64, i)), fade_in_ns));
            var at = st.places[i];
            var offset: kete.Point = .{ 0, 0 };
            // The word picked, going up (or back down): as it goes, it
            // turns into the title (and back).
            var title: f32 = 0;
            if (st.chosen) |c| {
                if (c == i) {
                    at = lerp2(st.places[i], top, eased);
                    offset = .{ 0, top_offset[1] * eased };
                    title = moving;
                } else alpha *= 1 - moving;
            } else if (st.returning) |r| {
                if (r == i) {
                    at = lerp2(top, st.places[i], eased);
                    offset = .{ 0, top_offset[1] * (1 - eased) };
                    title = 1 - moving;
                } else alpha *= moving;
            }
            if (alpha <= 0) continue;
            const outline = if (hint_word == i) hint_alpha else 0;
            var body = cx.make(kete.Opacity{ .opacity = alpha * (1 - title), .child = cx.make(kete.RoundedBox{
                .border_color = t.primary.withAlpha(outline),
                .border_width = 2,
                .radius = .all(word_size),
                .child = cx.make(kete.Padding{ .padding = .symmetric(28, 10), .child = cx.make(kete.Text{
                    .text = w.text,
                    .wrap = false,
                    .style = .{ .size = word_size },
                }) }),
            }) });
            // Only the words showing can be picked.
            if (st.chosen == null) {
                const press = a.create(Press) catch continue;
                press.* = .{ .page = self, .word = i, .now = now };
                body = cx.make(kete.Pressable{ .on_press = .of(press, Press.press), .child = body });
            }
            layers.append(a, cx.make(kete.Place{ .at = at, .offset = offset, .child = body })) catch {};
            if (title > 0) layers.append(a, cx.make(kete.Place{ .at = at, .offset = offset, .child = cx.make(kete.Opacity{
                .opacity = title,
                .child = cx.make(kete.Text{ .text = locale.text("Language"), .wrap = false, .style = .{ .size = word_size } }),
            }) })) catch {};
        }

        // The languages the word picked is "hello" in, between the title
        // and the buttons; and the buttons.
        if (st.chosen) |c| {
            const list_alpha = clamp01(ratio(since_change -| list_after, list_fade_ns));
            var rows: std.ArrayList(kete.Widget) = .empty;
            for (words[c].languages, 0..) |l, i| {
                const sel = a.create(Select) catch continue;
                sel.* = .{ .page = self, .index = i, .language = l };
                const chosen = i == st.selected;
                rows.append(a, cx.make(kete.Pressable{ .on_press = .of(sel, Select.select), .child = cx.make(kete.RoundedBox{
                    .color = if (chosen) t.primary_container else null,
                    .radius = .all(28),
                    .child = cx.make(kete.SizedBox{
                        .width = 560,
                        .child = cx.make(kete.Padding{ .padding = .symmetric(0, 14), .child = cx.make(kete.Text{
                            .text = l.name(),
                            .text_align = .center,
                            .style = .{ .size = 26, .color = if (chosen) t.on_primary_container else t.on_surface },
                        }) }),
                    }),
                }) })) catch {};
            }
            layers.append(a, cx.make(kete.Padding{
                .padding = .{ .top = parts.title_top + parts.title_height, .bottom = parts.margin + parts.height + parts.above_buttons },
                .child = cx.make(kete.Align{ .child = cx.make(kete.ScaleDown{ .child = cx.make(kete.Opacity{
                    .opacity = list_alpha,
                    .child = cx.make(kete.Column{ .fill = false, .spacing = 4, .cross_axis_alignment = .center, .children = rows.items }),
                }) }) }),
            })) catch {};
            const back = a.create(Back) catch return cx.make(kete.Overlay{ .children = layers.items });
            back.* = .{ .state = st, .now = now };
            layers.append(a, cx.make(kete.Padding{ .padding = .{ .bottom = parts.margin }, .child = cx.make(kete.Align{
                .alignment = .bottom_center,
                .child = cx.make(kete.Opacity{
                    .opacity = list_alpha,
                    .child = parts.buttons(cx, .of(back, Back.back), locale.text("Next"), self.on_next, false),
                }),
            }) })) catch {};
        }
        if (busy) cx.requestFrame();
        return cx.make(kete.RoundedBox{ .color = t.surface, .child = cx.make(kete.Overlay{ .children = layers.items }) });
    }
};

/// A word picked: its first language chosen.
const Press = struct {
    page: *const Page,
    word: usize,
    now: u64,

    fn press(p: *Press) void {
        p.page.state.pick(p.word, p.now);
        if (p.page.on_select) |f| f.call(words[p.word].languages[0]);
    }
};

const Back = struct {
    state: *State,
    now: u64,

    fn back(b: *Back) void {
        b.state.back(b.now);
    }
};

/// One of the word's languages, chosen.
const Select = struct {
    page: *const Page,
    index: usize,
    language: Language,

    fn select(x: *Select) void {
        x.page.state.selected = x.index;
        if (x.page.on_select) |f| f.call(x.language);
    }
};

fn ratio(n: u64, d: u64) f32 {
    return @floatCast(@as(f64, @floatFromInt(n)) / @as(f64, @floatFromInt(d)));
}

fn clamp01(v: f32) f32 {
    return std.math.clamp(v, 0, 1);
}

fn lerp2(from: [2]f32, to: [2]f32, k: f32) [2]f32 {
    return .{ from[0] + (to[0] - from[0]) * k, from[1] + (to[1] - from[1]) * k };
}

const testing = std.testing;

test "a word for each language, the most spoken first, with its places in order" {
    try testing.expectEqualStrings("Hello", words[0].text);
    try testing.expectEqual(@as(usize, 5), words[0].languages.len);
    try testing.expectEqual(Language.en_us, words[0].languages[0]);
    // Chinese's greeting, Simplified and Traditional.
    try testing.expectEqualStrings("你好", words[1].text);
    try testing.expectEqualSlices(Language, &.{ .zh_cn, .zh_tw }, words[1].languages);
    // Hindi's greeting, which Marathi and Nepali share.
    try testing.expectEqualStrings("नमस्ते", words[2].text);
    try testing.expectEqualSlices(Language, &.{ .hi_in, .mr_in, .ne_np }, words[2].languages);
    try testing.expectEqual(Language.es_mx, words[3].languages[0]);
    var n: usize = 0;
    for (words) |w| n += w.languages.len;
    try testing.expectEqual(Language.by_speakers.len, n);
    try testing.expect(words.len <= max_words);
}

test "words are placed apart, on the screen" {
    var st: State = .{};
    st.place(1234);
    for (st.places[0..words.len], 0..) |p, i| {
        try testing.expect(p[0] > 0.05 and p[0] < 0.95 and p[1] > 0.05 and p[1] < 0.95);
        for (st.places[0..i]) |q| {
            // As far apart as they look, on a screen 1.6 times as wide.
            const dx = (p[0] - q[0]) * wide;
            const dy = p[1] - q[1];
            try testing.expect(dx * dx + dy * dy > min_apart * min_apart);
        }
    }
}
