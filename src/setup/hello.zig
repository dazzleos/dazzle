//! Setup's first page: "Hello" in every language, before anyone has said
//! which one they speak. English's is in the middle, biggest; a column of
//! others runs through it, above and below, and columns either side of
//! that, smaller further out (each pair filled a side at a time, so the
//! sides stay even): the most spoken nearest the middle. Every word is on
//! the one screen, all of them smaller on a smaller screen. The words fade
//! in, the most spoken first. Then an outline fades in and out around each
//! in turn, to show they can be picked (there is no language yet to say so
//! in), until the keyboard moves the focus to one.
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
//! In the bottom left corner, how to turn the screen reader on: Super and
//! R (the key's name in English, as it is printed on few keyboards in
//! any other way: there is no language yet). With it on, each word is
//! said, with its language's name in English ("Hola, Spanish"); the
//! arrows go from one to the next, the most spoken first.
//!
//! Everything moves by the time since it started (or since a word was
//! picked or Back pressed), so the page is made again each frame while
//! anything moves: faded with `kete.Opacity`, placed with `kete.Place`
//! (out from the middle, by the page's size at its last layout).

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

/// A column of words: how many at most, and their size (on a screen 1080
/// high, if they fit).
const Column = struct { count: usize, size: f32 };

/// English's size.
const first_size = 72;
/// The middle column, through English.
const middle: Column = .{ .count = 7, .size = 56 };
/// The columns either side, out from the middle (as many as needed).
const rings = [_]Column{ .{ .count = 8, .size = 46 }, .{ .count = 9, .size = 38 }, .{ .count = 10, .size = 32 } };
/// How far apart a column's words are (down), as a multiple of their size.
const pitch = 1.9;
/// Space around a word (its outline's), and between columns.
const pad_x = 28;
const pad_y = 10;
const gap = 36;
/// The words smaller than this are dimmer.
const dim_below = 40;
/// How much of the screen the words may cover, across and down.
const cover = 0.94;

const n_columns = 1 + 2 * rings.len;
const max_slots = blk: {
    var n = middle.count;
    for (rings) |r| n += 2 * r.count;
    break :blk n;
};

comptime {
    if (words.len > max_slots) @compileError("more words than places for them: add a ring");
}

/// A word: where its middle is (from the screen's middle), and its size.
pub const Slot = struct {
    x: f32,
    y: f32,
    size: f32,
    dim: bool,
};

/// Measures text (its width at a size): the window's font's, or a test's.
pub const Measure = struct {
    context: *const anyopaque,
    width: *const fn (context: *const anyopaque, size: f32, text: []const u8) f32,

    fn of(m: Measure, size: f32, text: []const u8) f32 {
        return m.width(m.context, size, text);
    }
};

/// Where each word goes on a screen `w` by `h` (in `words`' order), and
/// how much smaller than their full size they are.
pub const Arrangement = struct {
    slots: [words.len]Slot,
    scale: f32,

    pub fn of(m: Measure, w: f32, h: f32) Arrangement {
        // Which column and row each word goes in: the middle column's from
        // its middle out; then each ring's, right and left in turn.
        var order: [max_slots]struct { col: usize, row: usize } = undefined;
        var n: usize = 0;
        for (0..n_columns) |ci| {
            if (ci > 0 and ci % 2 == 0) continue;
            const c = column(ci);
            for (0..c.count) |k| {
                const row = outward(c.count, k);
                if (ci == 0) {
                    order[n] = .{ .col = 0, .row = row };
                    n += 1;
                } else for ([_]usize{ ci, ci + 1 }) |col| {
                    order[n] = .{ .col = col, .row = row };
                    n += 1;
                }
            }
        }
        // At full size: down from the middle, and each column's width.
        var a: Arrangement = .{ .slots = undefined, .scale = 1 };
        var col_of: [words.len]usize = undefined;
        var widths: [n_columns]f32 = @splat(0);
        var tall: f32 = 0;
        for (&a.slots, &col_of, words, order[0..words.len], 0..) |*s, *col, word, o, i| {
            const c = column(o.col);
            const mid = c.count / 2;
            const size: f32 = if (i == 0) first_size else c.size;
            const from_mid = @as(f32, @floatFromInt(o.row)) - @as(f32, @floatFromInt(mid));
            var y = from_mid * c.size * pitch;
            // The middle column's spread out from English, which is bigger.
            if (o.col == 0 and i > 0) y += std.math.sign(from_mid) * (first_size - middle.size) * 0.7;
            s.* = .{ .x = 0, .y = y, .size = size, .dim = c.size < dim_below };
            col.* = o.col;
            widths[o.col] = @max(widths[o.col], m.of(size, word.text) + 2 * pad_x);
            tall = @max(tall, @abs(y) + size / 2 + pad_y);
        }
        // Across: each column out from the one inside it.
        var xs: [n_columns]f32 = @splat(0);
        var wide: f32 = widths[0] / 2;
        for (1..n_columns) |ci| {
            if (widths[ci] == 0) continue;
            const inner = if (ci <= 2) 0 else ci - 2;
            const side: f32 = if (ci % 2 == 1) 1 else -1;
            xs[ci] = xs[inner] + side * (widths[inner] / 2 + gap + widths[ci] / 2);
            wide = @max(wide, @abs(xs[ci]) + widths[ci] / 2);
        }
        // As big as fits: the size for the screen's height, if it can be.
        a.scale = @min(h / 1080, cover * w / 2 / wide, cover * h / 2 / tall);
        for (&a.slots, col_of) |*s, col| {
            s.x = xs[col] * a.scale;
            s.y *= a.scale;
            s.size *= a.scale;
        }
        return a;
    }

    /// The middle column (0), then each ring's right and left.
    fn column(ci: usize) Column {
        return if (ci == 0) middle else rings[(ci - 1) / 2];
    }

    /// A column of `count`'s `k`th row, from its middle out (up first).
    fn outward(count: usize, k: usize) usize {
        const mid = count / 2;
        const d = (k + 1) / 2;
        return if (k % 2 == 1) mid - d else mid + d;
    }
};

/// When things happen (ns).
const fade_in_after: u64 = 400 * std.time.ns_per_ms;
/// Between one word starting to fade in and the next.
const fade_in_step: u64 = 90 * std.time.ns_per_ms;
const fade_in_ns: u64 = 700 * std.time.ns_per_ms;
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

pub const State = struct {
    /// When the words started fading in (null: not yet made).
    start_ns: ?u64 = null,
    /// The word picked, if one is; and which of its languages is chosen.
    chosen: ?usize = null,
    selected: usize = 0,
    /// The word last picked, going back to its place (after the arrow).
    returning: ?usize = null,
    /// When the last was picked, or the arrow pressed.
    changed_ns: u64 = 0,
    /// The arrangement, for the size it was made for.
    arrangement: ?Arrangement = null,
    arranged_for: kete.Size = .{},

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
        const background = kete.RoundedBox{ .color = t.surface };
        // Laid out by the page's size, known from its last layout.
        const size: kete.Size = if (cx.anchor().node) |n| n.size else .{};
        if (st.start_ns == null) st.start_ns = now;
        const font = cx.ui.font orelse return cx.make(background);
        if (size.w <= 0 or size.h <= 0) {
            cx.requestFrame();
            return cx.make(background);
        }
        const measure: Measure = .{ .context = font, .width = fontWidth };
        if (st.arrangement == null or st.arranged_for.w != size.w or st.arranged_for.h != size.h) {
            st.arrangement = .of(measure, size.w, size.h);
            st.arranged_for = size;
        }
        const arr = &st.arrangement.?;
        const shown = words.len;

        const since = now -| st.start_ns.?;
        const since_change = now -| st.changed_ns;
        const moving = clamp01(ratio(since_change, move_ns));
        const eased = kete.Easing.outCubic.lerp(@as(f32, 0), 1, moving);
        const all_in = fade_in_after + fade_in_step * @as(u64, shown) + fade_in_ns;
        var busy = since < all_in or since_change < move_ns + list_after + list_fade_ns;

        // The outline's turn: which word, and how strongly.
        var hint_word: ?usize = null;
        var hint_alpha: f32 = 0;
        const hint_from = fade_in_after + fade_in_step * @as(u64, shown) + hint_after;
        // (Not once the keyboard has moved the focus to a word: its ring
        // shows which.)
        const keyboard = cx.ui.focus_visible and cx.ui.focused != null;
        if (st.chosen == null and st.returning == null and since >= hint_from and !keyboard) {
            const into = since - hint_from;
            hint_word = @intCast((into / hint_turn_ns) % @as(u64, shown));
            const phase = ratio(into % hint_turn_ns, hint_turn_ns);
            hint_alpha = if (phase < 0.3) phase / 0.3 else if (phase < 0.65) 1 else if (phase < 0.95) (0.95 - phase) / 0.3 else 0;
            hint_alpha = kete.Easing.inOutSine.lerp(@as(f32, 0), 1, clamp01(hint_alpha));
            busy = true;
        }
        if (st.returning != null and since_change >= move_ns) st.returning = null;

        var layers: std.ArrayList(kete.Widget) = .empty;
        for (arr.slots, 0..) |s, i| {
            // Fading in, the most spoken first.
            var alpha = clamp01(ratio(since -| (fade_in_after + fade_in_step * @as(u64, i)), fade_in_ns));
            var at: [2]f32 = .{ 0.5, 0.5 };
            var offset: kete.Point = .{ s.x, s.y };
            var word_size = s.size;
            // The word picked, going up (or back down): as it goes, it
            // turns into the title (and back).
            var title: f32 = 0;
            if (st.chosen) |c| {
                if (c == i) {
                    at = lerp2(at, top, eased);
                    offset = lerp2(offset, top_offset, eased);
                    word_size = std.math.lerp(s.size, parts.title_size, eased);
                    title = moving;
                } else alpha *= 1 - moving;
            } else if (st.returning) |r| {
                if (r == i) {
                    at = lerp2(top, at, eased);
                    offset = lerp2(top_offset, offset, eased);
                    word_size = std.math.lerp(parts.title_size, s.size, eased);
                    title = 1 - moving;
                } else alpha *= moving;
            }
            if (alpha <= 0) continue;
            const outline = if (hint_word == i) hint_alpha else 0;
            var body = cx.make(kete.Opacity{ .opacity = alpha * (1 - title), .child = cx.make(kete.RoundedBox{
                .border_color = t.primary.withAlpha(outline),
                .border_width = 2,
                .radius = .all(word_size),
                .child = cx.make(kete.Padding{ .padding = .symmetric(pad_x * arr.scale, pad_y * arr.scale), .child = cx.make(kete.Text{
                    .text = words[i].text,
                    .wrap = false,
                    .style = .{ .size = word_size, .color = if (s.dim) t.on_surface.withAlpha(0.72) else t.on_surface },
                }) }),
            }) });
            // Only the words showing can be picked.
            if (st.chosen == null) {
                const press = a.create(Press) catch continue;
                press.* = .{ .page = self, .word = i, .now = now };
                body = cx.make(kete.Accessible{ .role = .button, .label = spoken(cx, i), .child = cx.make(kete.Pressable{ .on_press = .of(press, Press.press), .child = body }) });
            }
            layers.append(a, cx.make(kete.Place{ .at = at, .offset = offset, .child = body })) catch {};
            if (title > 0) layers.append(a, cx.make(kete.Place{ .at = at, .offset = offset, .child = cx.make(kete.Opacity{
                .opacity = title,
                .child = cx.make(kete.Text{ .text = locale.text("Language"), .wrap = false, .style = .{ .size = parts.title_size } }),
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
                rows.append(a, cx.make(kete.Accessible{ .role = .option, .label = l.name(), .selected = chosen, .child = cx.make(parts.Press{ .on_press = .of(sel, Select.select), .on_enter = .of(sel, Select.selectAndGoOn), .child = cx.make(kete.RoundedBox{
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
                }) }) })) catch {};
            }
            layers.append(a, cx.make(kete.Padding{
                .padding = .{ .top = parts.title_top + parts.title_height, .bottom = parts.margin + parts.height + parts.above_buttons },
                .child = cx.make(kete.Align{ .child = cx.make(kete.ScaleDown{ .child = cx.make(kete.Opacity{
                    .opacity = list_alpha,
                    .child = cx.make(kete.Accessible{ .role = .listbox, .child = cx.make(parts.List{ .child = cx.make(kete.Column{ .fill = false, .spacing = 4, .cross_axis_alignment = .center, .children = rows.items }) }) }),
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
        layers.append(a, readerHint(cx)) catch {};
        if (busy) cx.requestFrame();
        // The words, a list for the keyboard (in order, the most spoken first).
        const all = cx.make(kete.Overlay{ .children = layers.items });
        return cx.make(kete.RoundedBox{ .color = t.surface, .child = if (st.chosen == null) cx.make(parts.List{ .across = true, .child = all }) else all });
    }
};

/// What the screen reader says of word `i`: it, and its first language's
/// name in English (without its country): "Hola, Spanish".
fn spoken(cx: *kete.BuildContext, i: usize) []const u8 {
    const english = words[i].languages[0].englishName();
    const name = english[0 .. std.mem.indexOf(u8, english, " (") orelse english.len];
    return cx.fmt("{s}, {s}", .{ words[i].text, name });
}

/// How to turn the screen reader on, in the bottom left corner, level
/// with the buttons: a voice, and Super + R.
fn readerHint(cx: *kete.BuildContext) kete.Widget {
    const t = cx.theme();
    const color = t.on_surface_variant;
    return cx.make(kete.Padding{ .padding = .{ .left = parts.margin, .bottom = parts.margin }, .child = cx.make(kete.Align{
        .alignment = .bottom_left,
        .child = cx.make(kete.SizedBox{ .height = parts.height, .child = cx.make(kete.Row{ .fill = false, .spacing = 12, .cross_axis_alignment = .center, .children = cx.arena.dupe(kete.Widget, &.{
            cx.make(kete.Icon{ .icon = .record_voice_over, .size = 28, .color = color }),
            cx.make(kete.Text{ .text = "Super + R", .wrap = false, .style = .{ .size = 22, .color = color } }),
        }) catch &.{} }) }),
    }) });
}

fn fontWidth(context: *const anyopaque, size: f32, text: []const u8) f32 {
    const font: *const kete.font.Font = @ptrCast(@alignCast(context));
    return kete.font.measure(.{ .font = font, .size = size }, text);
}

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

    /// Chosen with Enter: on with it, to the next page.
    fn selectAndGoOn(x: *Select) void {
        x.select();
        if (x.page.on_next) |f| f.call();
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
}

/// About as wide as text is: half its size a character.
fn testWidth(_: *const anyopaque, size: f32, text: []const u8) f32 {
    return size * 0.55 * @as(f32, @floatFromInt(std.unicode.utf8CountCodepoints(text) catch text.len));
}

test "every word on the screen, apart, English in the middle and biggest, the sides even" {
    const m: Measure = .{ .context = undefined, .width = testWidth };
    for ([_][2]f32{ .{ 1920, 1080 }, .{ 1280, 720 }, .{ 800, 480 }, .{ 640, 480 }, .{ 480, 800 } }) |size| {
        const w, const h = size;
        const arr: Arrangement = .of(m, w, h);
        try testing.expect(arr.scale <= h / 1080);
        var left: usize = 0;
        var right: usize = 0;
        for (arr.slots, 0..) |s, i| {
            const half = m.of(s.size, words[i].text) / 2 + pad_x * arr.scale;
            try testing.expect(@abs(s.x) + half <= w / 2);
            try testing.expect(@abs(s.y) + s.size / 2 <= h / 2);
            if (s.x < 0) left += 1;
            if (s.x > 0) right += 1;
            // Apart from every other word, as their outlines are.
            for (arr.slots[0..i], 0..) |o, j| {
                const apart_x = @abs(s.x - o.x) >= half + m.of(o.size, words[j].text) / 2 + pad_x * arr.scale - 0.01;
                const apart_y = @abs(s.y - o.y) >= (s.size + o.size) / 2;
                try testing.expect(apart_x or apart_y);
            }
        }
        try testing.expect(right - left <= 1);
        try testing.expectEqual(@as(f32, 0), arr.slots[0].x);
        try testing.expectEqual(@as(f32, 0), arr.slots[0].y);
        for (arr.slots[1..]) |s| try testing.expect(s.size < arr.slots[0].size);
    }
    // Full size, on a screen 1080 high.
    try testing.expectEqual(@as(f32, 1), Arrangement.of(m, 1920, 1080).scale);
}
