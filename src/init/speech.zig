//! Starts the speech service (see src/sys/speech.zig): Reo's reo-speech,
//! as the Dazzle user, with no privileges.

const std = @import("std");
const linux = std.os.linux;
const sys = @import("sys");
const proto = sys.speech;
const print = sys.print;

/// Starts the service; its PID, or null if it could not be started.
pub fn start() ?linux.pid_t {
    const rc = linux.fork();
    switch (linux.errno(rc)) {
        .SUCCESS => if (rc != 0) return @intCast(rc),
        else => |e| {
            print(sys.log_error ++ "dazzle: speech: fork failed ({s})\n", .{@tagName(e)});
            return null;
        },
    }
    // Its output goes to the kernel log, as the shell's does.
    if (sys.kmsgFd()) |kmsg| {
        _ = linux.dup2(kmsg, 1);
        _ = linux.dup2(kmsg, 2);
    }
    sys.dropPrivileges() catch |err| {
        print(sys.log_warning ++ "dazzle: speech: cannot drop privileges ({s})\n", .{@errorName(err)});
        linux.exit(1);
    };
    const dirs = proto.dictionaries_dirs;
    var argv: [2 + dirs.len:null]?[*:0]const u8 = undefined;
    argv[0] = proto.program_path;
    argv[1] = proto.socket_path;
    for (dirs, argv[2..]) |dir, *arg| arg.* = dir;
    const envp = [_:null]?[*:0]const u8{};
    const err = linux.errno(linux.execve(proto.program_path, &argv, &envp));
    print(sys.log_warning ++ "dazzle: speech: cannot run {s} ({s})\n", .{ proto.program_path, @tagName(err) });
    linux.exit(127);
}
