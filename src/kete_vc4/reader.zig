//! What the screen reader says of an app (see `sys.reader`): each frame's
//! accessibility tree (kete's `accessibility.Sink`), made words and sent
//! to the shell, which says them while the reader is on. The focus moved,
//! what has it is said ("Wi-Fi, check box, not checked"); what changes in
//! it, the change ("checked", "30%", the letters typed); and what the app
//! announces, once what is being said is said. The focus come into a
//! part with a name of its own (a page, a dialog, a list), its name is
//! said first.

const std = @import("std");
const kete = @import("kete");
const sys = @import("sys");
const locale = @import("locale");

const a11y = kete.accessibility;
const Object = a11y.Object;
const Tree = a11y.Tree;

pub const Reader = struct {
    client: sys.reader.Client = .{},
    /// Where the focus is, as last sent (`current`).
    current: Words = .{},

    pub fn sink(r: *Reader) a11y.Sink {
        return .of(r);
    }

    pub fn close(r: *Reader) void {
        r.client.close();
    }

    pub fn update(r: *Reader, old: ?*const Tree, new: *const Tree) void {
        var words: Words = .{};
        if (changes(old, new, &words)) |kind| r.client.send(kind, words.text());
        // Where the focus is, kept by the shell for when the reader is
        // turned on.
        var whole: Words = .{};
        _ = changes(null, new, &whole);
        if (!std.mem.eql(u8, whole.text(), r.current.text())) {
            r.current = whole;
            r.client.send(.current, whole.text());
        }
    }

    pub fn remove(_: *Reader, _: *const Tree) void {}

    pub fn announce(r: *Reader, text: []const u8, live: a11y.LiveKind) void {
        r.client.send(if (live == .assertive) .interrupt else .queue, text);
    }
};

/// What to say from one frame's tree to the next, in `words`, and how
/// (null: nothing). A window come says its title, and what has the focus
/// in it.
pub fn changes(old: ?*const Tree, new: *const Tree, words: *Words) ?sys.reader.Kind {
    const prev = old orelse {
        words.add(new.objects[0].info.label);
        if (focusOf(new)) |f| {
            entered(null, new, f, words);
            describe(f, words);
        }
        return if (words.len > 0) .interrupt else null;
    };
    const f = focusOf(new) orelse return null;
    const was = if (focusOf(prev)) |p| (if (p.id == f.id) p else null) else null;
    // Come into a part with a name (another page, its focus where the
    // last's was): it, and what has the focus, again.
    entered(prev, new, f, words);
    const w = was orelse {
        describe(f, words);
        return .interrupt;
    };
    if (words.len > 0) {
        describe(f, words);
        return .interrupt;
    }
    // The same, changed: its name (all of it again), its state or value,
    // or its text (typed: what was typed, or deleted), or where its caret
    // is (the letter there).
    if (!std.mem.eql(u8, w.info.label, f.info.label)) {
        describe(f, words);
        return .interrupt;
    }
    var before: Words = .{};
    var after: Words = .{};
    states(w, &before);
    states(f, &after);
    if (!std.mem.eql(u8, before.text(), after.text())) {
        words.add(after.text());
        return if (words.len > 0) .interrupt else null;
    }
    const t0 = w.info.text orelse "";
    const t1 = f.info.text orelse "";
    if (!std.mem.eql(u8, t0, t1)) {
        const typed, const deleted = difference(t0, t1);
        words.add(if (typed.len > 0) typed else deleted);
        return if (words.len > 0) .interrupt else null;
    }
    if (w.info.caret != f.info.caret) if (f.info.caret) |at| {
        if (t1.len == 0) return null;
        letterAt(t1, at, words);
        return .interrupt;
    };
    return null;
}

/// The object with the keyboard's focus (the window itself, if nothing in
/// it has it, is not said).
fn focusOf(t: *const Tree) ?*const Object {
    const i = t.focused orelse return null;
    if (i == 0) return null;
    return &t.objects[i];
}

/// The parts with names of their own that focus `f` is in and the focus
/// in `old` was not, the outermost first: their names, what they say of
/// themselves (a page's time), and a dialog's or list's role.
fn entered(old: ?*const Tree, new: *const Tree, f: *const Object, words: *Words) void {
    var parts: [16]*const Object = undefined;
    var n: usize = 0;
    var at = f.parent;
    while (at) |i| : (at = new.objects[i].parent) {
        if (i == 0) break;
        const o = &new.objects[i];
        if (!isPart(o.info.role) or o.info.label.len == 0) continue;
        if (old) |t| if (focusWithin(t, o.id)) |was| if (std.mem.eql(u8, was.info.label, o.info.label)) continue;
        if (n == parts.len) break;
        parts[n] = o;
        n += 1;
    }
    while (n > 0) {
        n -= 1;
        words.add(parts[n].info.label);
        words.add(parts[n].info.description);
        switch (parts[n].info.role) {
            .dialog, .alertdialog, .list, .listbox => roleWords(parts[n].info, words),
            else => {},
        }
    }
}

/// Whether a role is of a part of a window, said as the focus comes in.
fn isPart(role: a11y.RoleKind) bool {
    return switch (role) {
        .region, .group, .dialog, .alertdialog, .form, .listbox, .radiogroup, .tablist, .list => true,
        else => false,
    };
}

/// `t`'s object `id`, if its focus is in it.
fn focusWithin(t: *const Tree, id: u32) ?*const Object {
    var at = t.focused;
    while (at) |i| : (at = t.objects[i].parent) {
        if (t.objects[i].id == id) return &t.objects[i];
    }
    return null;
}

/// "Name, its role, its state, its value": what an object is.
pub fn describe(o: *const Object, words: *Words) void {
    const info = o.info;
    const editable = isEditable(info.role);
    // Named by its label, or else what a text says (a text field's hint
    // of what to type in it, without one: "Password").
    words.add(if (info.label.len > 0) info.label else if (!editable) info.text orelse "" else info.placeholder);
    if (info.roledescription.len > 0) words.add(info.roledescription) else roleWords(info, words);
    states(o, words);
    if (editable) {
        const t = info.text orelse "";
        words.add(if (t.len > 0) t else locale.text("blank"));
    }
}

fn isEditable(role: a11y.RoleKind) bool {
    return switch (role) {
        .textbox, .searchbox, .combobox => true,
        else => false,
    };
}

fn roleWords(info: a11y.Info, words: *Words) void {
    words.add(switch (info.role) {
        .button => if (info.pressed != null) locale.text("toggle button") else locale.text("button"),
        .checkbox => locale.text("check box"),
        .radio => locale.text("radio button"),
        .@"switch" => locale.text("switch"),
        .slider => locale.text("slider"),
        .spinbutton => locale.text("spin button"),
        .textbox => locale.text("edit text"),
        .searchbox => locale.text("search"),
        .combobox => locale.text("combo box"),
        .link => locale.text("link"),
        .heading => locale.text("heading"),
        .menuitem, .menuitemcheckbox, .menuitemradio => locale.text("menu item"),
        .tab => locale.text("tab"),
        .dialog, .alertdialog => locale.text("dialog"),
        .alert => locale.text("alert"),
        .img => locale.text("image"),
        .progressbar => locale.text("progress bar"),
        .list, .listbox => locale.text("list"),
        else => "",
    });
    if (info.role == .heading) if (info.level) |l| {
        var buf: [16]u8 = undefined;
        words.add(std.fmt.bufPrint(&buf, "{s} {d}", .{ locale.text("level"), l }) catch "");
    };
}

/// Its state and value: "checked", "expanded", "30%".
fn states(o: *const Object, words: *Words) void {
    const info = o.info;
    if (info.checked) |c| words.add(if (info.role == .@"switch") switch (c) {
        .true => locale.text("on"),
        else => locale.text("off"),
    } else switch (c) {
        .true => locale.text("checked"),
        .false => locale.text("not checked"),
        .mixed => locale.text("partly checked"),
    });
    if (info.pressed) |p| words.add(switch (p) {
        .true => locale.text("pressed"),
        .false => locale.text("not pressed"),
        .mixed => locale.text("partly pressed"),
    });
    if (info.selected == true) words.add(locale.text("selected"));
    if (info.expanded) |e| words.add(if (e) locale.text("expanded") else locale.text("collapsed"));
    if (info.disabled) words.add(locale.text("dimmed"));
    if (info.required) words.add(locale.text("required"));
    if (info.invalid) words.add(locale.text("invalid entry"));
    if (info.valuetext.len > 0) {
        words.add(info.valuetext);
    } else if (info.valuenow) |v| {
        var buf: [32]u8 = undefined;
        const min = info.valuemin orelse 0;
        const max = info.valuemax orelse 0;
        const text = if (min == 0 and max == 1)
            std.fmt.bufPrint(&buf, "{d:.0}%", .{v * 100}) catch ""
        else if (@round(v) == v)
            std.fmt.bufPrint(&buf, "{d:.0}", .{v}) catch ""
        else
            std.fmt.bufPrint(&buf, "{d:.1}", .{v}) catch "";
        words.add(text);
    }
}

/// What was typed into `old` to make `new`, and what was deleted from it
/// (whole characters).
fn difference(old: []const u8, new: []const u8) struct { []const u8, []const u8 } {
    var p: usize = 0;
    while (p < old.len and p < new.len and old[p] == new[p]) p += 1;
    while (p > 0 and p < new.len and isContinuation(new[p])) p -= 1;
    while (p > 0 and p < old.len and isContinuation(old[p])) p -= 1;
    var s: usize = 0;
    while (s < old.len - p and s < new.len - p and old[old.len - 1 - s] == new[new.len - 1 - s]) s += 1;
    while (s > 0 and isContinuation(new[new.len - s])) s -= 1;
    while (s > 0 and isContinuation(old[old.len - s])) s -= 1;
    return .{ new[p .. new.len - s], old[p .. old.len - s] };
}

fn isContinuation(b: u8) bool {
    return b & 0xc0 == 0x80;
}

/// The letter at `at` (in characters) in `text`, or that it is the end.
fn letterAt(text: []const u8, at: usize, words: *Words) void {
    var it = std.unicode.Utf8View.initUnchecked(text).iterator();
    var i: usize = 0;
    while (it.nextCodepointSlice()) |ch| : (i += 1) {
        if (i < at) continue;
        words.add(if (std.mem.eql(u8, ch, " ")) locale.text("space") else ch);
        return;
    }
    words.add(locale.text("blank"));
}

/// Words said one after another, with commas between.
pub const Words = struct {
    buf: [sys.reader.max_line - 16]u8 = undefined,
    len: usize = 0,

    pub fn add(w: *Words, part_: []const u8) void {
        const part = std.mem.trim(u8, part_, " \t\n");
        if (part.len == 0) return;
        const sep = if (w.len > 0) ", " else "";
        const room = w.buf.len - w.len;
        if (sep.len + part.len > room) return;
        @memcpy(w.buf[w.len..][0..sep.len], sep);
        @memcpy(w.buf[w.len + sep.len ..][0..part.len], part);
        w.len += sep.len + part.len;
    }

    pub fn text(w: *const Words) []const u8 {
        return w.buf[0..w.len];
    }
};

const testing = std.testing;

fn obj(id: u32, info: a11y.Info) Object {
    return .{ .id = id, .info = info, .bounds = .{ .x = 0, .y = 0, .w = 10, .h = 10 }, .parent = 0, .children = &.{}, .node = null };
}

fn said(o: Object) ![]const u8 {
    const S = struct {
        var w: Words = .{};
    };
    S.w = .{};
    describe(&o, &S.w);
    return S.w.text();
}

test "what an object is, said" {
    try testing.expectEqualStrings("OK, button", try said(obj(2, .{ .role = .button, .label = "OK" })));
    try testing.expectEqualStrings("Wi-Fi, check box, not checked", try said(obj(2, .{ .role = .checkbox, .label = "Wi-Fi", .checked = .false })));
    try testing.expectEqualStrings("Dark mode, switch, on", try said(obj(2, .{ .role = .@"switch", .label = "Dark mode", .checked = .true })));
    try testing.expectEqualStrings("Volume, slider, 30%", try said(obj(2, .{ .role = .slider, .label = "Volume", .valuenow = 0.3, .valuemin = 0, .valuemax = 1 })));
    try testing.expectEqualStrings("slider, 7", try said(obj(2, .{ .role = .slider, .valuenow = 7, .valuemin = 0, .valuemax = 10 })));
    try testing.expectEqualStrings("Name, edit text, Ada", try said(obj(2, .{ .role = .textbox, .label = "Name", .text = "Ada" })));
    try testing.expectEqualStrings("Name, edit text, blank", try said(obj(2, .{ .role = .textbox, .label = "Name", .text = "" })));
    try testing.expectEqualStrings("Password, password, blank", try said(obj(2, .{ .role = .textbox, .label = "Password", .roledescription = "password", .text = "" })));
    try testing.expectEqualStrings("Password, edit text, blank", try said(obj(2, .{ .role = .textbox, .placeholder = "Password", .text = "" })));
    try testing.expectEqualStrings("Settings, heading, level 1", try said(obj(2, .{ .role = .heading, .label = "Settings", .level = 1 })));
    try testing.expectEqualStrings("Hello", try said(obj(2, .{ .role = .paragraph, .text = "Hello" })));
    try testing.expectEqualStrings("Save, button, dimmed", try said(obj(2, .{ .role = .button, .label = "Save", .disabled = true })));
}

test "typed and deleted" {
    try testing.expectEqualStrings("a", difference("Ad", "Ada")[0]);
    try testing.expectEqualStrings("a", difference("Ada", "Ad")[1]);
    try testing.expectEqualStrings("é", difference("caf", "café")[0]);
    try testing.expectEqualStrings("x", difference("ab", "axb")[0]);
}

/// A tree of the window and one object, focused.
fn treeOf(gpa: std.mem.Allocator, o: Object) !*Tree {
    const t = try gpa.create(Tree);
    t.* = .{ .arena = .init(gpa) };
    const a = t.arena.allocator();
    t.objects = try a.dupe(Object, &.{
        .{ .id = 1, .info = .{ .role = .generic, .label = "App" }, .bounds = .{ .x = 0, .y = 0, .w = 100, .h = 100 }, .parent = null, .children = try a.dupe(u32, &.{1}), .node = null },
        o,
    });
    t.focused = 1;
    for (t.objects, 0..) |x, i| try t.by_id.put(a, x.id, @intCast(i));
    return t;
}

fn free(gpa: std.mem.Allocator, t: *Tree) void {
    t.deinit();
    gpa.destroy(t);
}

test "what changes, said" {
    const gpa = testing.allocator;
    const field = try treeOf(gpa, obj(2, .{ .role = .textbox, .label = "Name", .text = "Ad", .caret = 2 }));
    defer free(gpa, field);
    var w: Words = .{};
    // A window come: its title, and what has the focus.
    try testing.expectEqual(sys.reader.Kind.interrupt, changes(null, field, &w).?);
    try testing.expectEqualStrings("App, Name, edit text, Ad", w.text());
    // A letter typed.
    const typed = try treeOf(gpa, obj(2, .{ .role = .textbox, .label = "Name", .text = "Ada", .caret = 3 }));
    defer free(gpa, typed);
    w = .{};
    try testing.expectEqual(sys.reader.Kind.interrupt, changes(field, typed, &w).?);
    try testing.expectEqualStrings("a", w.text());
    // The caret moved back: the letter it is on.
    const moved = try treeOf(gpa, obj(2, .{ .role = .textbox, .label = "Name", .text = "Ada", .caret = 1 }));
    defer free(gpa, moved);
    w = .{};
    _ = changes(typed, moved, &w);
    try testing.expectEqualStrings("d", w.text());
    // Nothing changed: nothing said.
    w = .{};
    try testing.expect(changes(moved, moved, &w) == null);
    // The focus moved on.
    const box = try treeOf(gpa, obj(3, .{ .role = .checkbox, .label = "Wi-Fi", .checked = .false }));
    defer free(gpa, box);
    w = .{};
    try testing.expectEqual(sys.reader.Kind.interrupt, changes(moved, box, &w).?);
    try testing.expectEqualStrings("Wi-Fi, check box, not checked", w.text());
    // Checked: only that.
    const checked = try treeOf(gpa, obj(3, .{ .role = .checkbox, .label = "Wi-Fi", .checked = .true }));
    defer free(gpa, checked);
    w = .{};
    _ = changes(box, checked, &w);
    try testing.expectEqualStrings("checked", w.text());
}

test "the focus come into a part with a name: its name first" {
    const gpa = testing.allocator;
    const t = try gpa.create(Tree);
    defer {
        t.deinit();
        gpa.destroy(t);
    }
    t.* = .{ .arena = .init(gpa) };
    const a = t.arena.allocator();
    t.objects = try a.dupe(Object, &.{
        .{ .id = 1, .info = .{ .role = .generic, .label = "Setup" }, .bounds = .{ .x = 0, .y = 0, .w = 100, .h = 100 }, .parent = null, .children = try a.dupe(u32, &.{1}), .node = null },
        .{ .id = 2, .info = .{ .role = .region, .label = "Keyboard" }, .bounds = .{ .x = 0, .y = 0, .w = 100, .h = 100 }, .parent = 0, .children = try a.dupe(u32, &.{2}), .node = null },
        .{ .id = 3, .info = .{ .role = .radio, .label = "US", .checked = .true }, .bounds = .{ .x = 0, .y = 0, .w = 10, .h = 10 }, .parent = 1, .children = &.{}, .node = null },
    });
    t.focused = 2;
    for (t.objects, 0..) |x, i| try t.by_id.put(a, x.id, @intCast(i));
    const before = try treeOf(gpa, obj(9, .{ .role = .button, .label = "Next" }));
    defer free(gpa, before);
    var w: Words = .{};
    _ = changes(before, t, &w);
    try testing.expectEqualStrings("Keyboard, US, radio button, checked", w.text());
    // Nothing changed: nothing said.
    w = .{};
    try testing.expect(changes(t, t, &w) == null);
    // Another page in its place (the focus where it was): its name, and
    // what has the focus.
    const t2 = try gpa.create(Tree);
    defer {
        t2.deinit();
        gpa.destroy(t2);
    }
    t2.* = .{ .arena = .init(gpa) };
    const a2 = t2.arena.allocator();
    t2.objects = try a2.dupe(Object, t.objects);
    t2.objects[1].info.label = "Time";
    t2.objects[1].info.description = "10:42, Wednesday 16 December 2026";
    t2.focused = 2;
    for (t2.objects, 0..) |x, i| try t2.by_id.put(a2, x.id, @intCast(i));
    w = .{};
    _ = changes(t, t2, &w);
    try testing.expectEqualStrings("Time, 10:42, Wednesday 16 December 2026, US, radio button, checked", w.text());
    // The time changed, the focus not moved: nothing said.
    t2.objects[1].info.description = "10:43, Wednesday 16 December 2026";
    w = .{};
    try testing.expect(changes(t2, t2, &w) == null);
}
