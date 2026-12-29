# Building Dazzle

Dazzle builds on Linux (x86-64 or ARM64).

## Requirements

- `make`, `flex`, `bison`, `bc`, `git`, `curl`, `xz` and the ARM and ARM64
  GCC cross compilers. On Debian or Ubuntu:

  ```sh
  sudo apt install make flex bison bc git curl xz-utils gcc-arm-linux-gnueabihf gcc-aarch64-linux-gnu binutils-aarch64-linux-gnu
  ```

- Zig 0.17.1. `scripts/zig` downloads it on first use if it is not on your
  PATH.
- Optionally, QEMU and `fdtput`, to boot the system without a Pi
  (`sudo apt install qemu-system-arm device-tree-compiler`).

The build checks for these and names any that are missing.

## Building

```sh
scripts/build
```

This makes `zig-out/dazzle.img`, the SD card image, ready to write to a
card with Raspberry Pi Imager (Use Custom) or `dd`. It also makes the apps
(`zig-out/apps`) and the system as an update (`zig-out/os`), signed with
Ed25519 (`-Dsigning-key=<seed-hex-or-file>` or `DAZZLE_SIGNING_KEY`).

The first build fetches the Raspberry Pi kernel into `build/linux-rpi` and
builds it, which takes a while; later builds redo only what changed. The
commit is the one `build.zig` names, so the same Dazzle commit builds the
same kernel; `-Dlinux-latest=true` builds the branch's tip instead and says
what it was, and `-Doffline=true` builds what is already there. The Kernel
workflow moves the named commit on when the branch has gone ahead, once it
has built the kernels with it and booted the image they are in.

## Other steps

```sh
scripts/zig build test       # the unit tests, on the build machine
scripts/zig build programs   # just the programs
scripts/zig build kernel     # just the kernels
scripts/zig build serve      # serve zig-out/os and zig-out/apps over HTTPS
                             # (-- --source=motu=../motu/zig-out: and Motu's)
scripts/zig build qemu       # boot in QEMU, as a Pi Zero
scripts/boot-test            # boot the image in FauxPi and check it comes up
```

`dazzle-serve` signs for the server with the `Dazzle Test CA`, whose key
is in this repository: build the system with `-Dtest-ca` to trust it (for
testing only — a build that trusts it takes software from anyone who can
answer for the server, so a build to be given out never does).

`scripts/zig build qemu -Dqemu-board=pi3b` boots as another board
(`pi1a+`, `pi2b`, `pi3b` or `pi3a+`). QEMU cannot show the display: it is
for checking the kernel, init and the network, with the log on the serial
console and at `http://localhost:8080/`.

`scripts/boot-test` boots `zig-out/dazzle.img` in
[FauxPi](https://github.com/fauxpi/fauxpi), a Raspberry Pi simulator, and
waits for the shell to say what display it got — which is the part QEMU
cannot reach, since it shows no display at all. It takes an image and a
board (`scripts/boot-test zig-out/dazzle.img 3b+`, for the ARMv7 kernel;
`4b` for a VideoCore VI, which FauxPi is still filling in — it comes up,
but the kernel's vc4 driver warns on the way, so CI reports that board
without letting it fail the build);
FauxPi is fetched and built into `build/fauxpi/` the first time, which
takes a few minutes, and the commit is named in the script. The image's
own CI boots it this way before publishing it. A simulator is not a Pi,
so this says the system comes up, not that it works on the hardware.

## Testing on a Pi

Options for testing go on the kernel's command line: a slot's
`cmdline.txt` on the card's first partition (`slot-a/` or `slot-b/`, the
one `config.txt`'s `os_prefix` names), on its one line.

- `dazzle.remote=<six digits>`: remote control (`src/shell/remote.zig`) on
  port 8080, with that code.
- `dazzle.log_server=on`: the system's log over HTTP, on port 80.

With remote control on, `/setup` restarts the computer into setup once
(the card's files are kept; finishing it starts the desktop again).
