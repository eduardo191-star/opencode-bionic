# opencode for Termux — native Android build (Bionic aarch64)

> [opencode](https://opencode.ai), the open-source AI coding agent, running
> **natively on your Android phone** through Termux. No proot, no chroot, no
> VM, no root, no glibc. One self-contained binary, a signed apt repository,
> two channels (stable and dev).

<!-- versions:badges -->
[![opentui-js](https://img.shields.io/badge/opentui--js-@androidtui%400.9.7-green.svg)](https://www.npmjs.com/package/@androidtui/core)
[![opentui-so](https://img.shields.io/badge/libopentui.so-@androidtui%400.9.7-green.svg)](https://www.npmjs.com/package/@androidtui/core-android-arm64)
<!-- /versions:badges -->

## Screenshots

Native TUI, rendered on-device — no proot, no VNC, no WebView:

<p align="center">
  <img src="https://raw.githubusercontent.com/eduardo191-star/opencode-bionic/main/docs/assets/tui-welcome.png" width="49%" alt="opencode welcome page in Termux on Android">
  <img src="https://raw.githubusercontent.com/eduardo191-star/opencode-bionic/main/docs/assets/tui-models.png" width="49%" alt="opencode model picker in Termux, including free models">
</p>

Free models are in the picker too — you can start coding without paying for
anything.

## Install

Pick a line, paste one command inside Termux:

**Stable** *(newest upstream release — default, recommended)* — copy, paste, run:

```sh
curl -fsSL https://raw.githubusercontent.com/eduardo191-star/opencode-bionic/main/repo-setup.sh | bash
```

**v1** *(legacy 1.x line)*:

```sh
curl -fsSL https://raw.githubusercontent.com/eduardo191-star/opencode-bionic/main/repo-setup.sh | OPENCODE_CHANNEL=v1 bash
```

**Dev** *(bleeding edge)*:

```sh
curl -fsSL https://raw.githubusercontent.com/eduardo191-star/opencode-bionic/main/repo-setup.sh | OPENCODE_CHANNEL=dev bash
```

The script installs the signing key, points apt at this repo, and installs
opencode. From then on `pkg upgrade opencode` keeps you current. Prefer
typing the commands yourself?

```bash
mkdir -p $PREFIX/etc/apt/trusted.gpg.d $PREFIX/etc/apt/sources.list.d
curl -fsSL https://eduardo191-star.github.io/opencode-bionic/opencode-bionic.gpg \
  -o $PREFIX/etc/apt/trusted.gpg.d/opencode-bionic.gpg
echo "deb [arch=aarch64] https://eduardo191-star.github.io/opencode-bionic stable main" \
  > $PREFIX/etc/apt/sources.list.d/opencode-bionic.list
pkg update && pkg install opencode
```

To switch lines — say, stable to v1 — rerun the one-liner for the other line
(it rewrites the sources entry and installs across downgrades), or edit the
suite (`stable`/`v1`/`dev`) in
`$PREFIX/etc/apt/sources.list.d/opencode-bionic.list` yourself. The package
is `opencode` on every line.

Each apt line only ever carries the **newest** build on that line — apt
downloads a `.deb` from `pool/<line>/` (rebuilt from the newest release on
every publish), so `pkg install opencode=<old version>` won't work and there
is nothing older to downgrade to. To install or pin a specific/older build,
use `install.sh` with `OPENCODE_VERSION`, or grab the `.deb` from that
release's assets (`releases/download/v<ver>/`); the recipe is in the
[FAQ](#faq).

### Channels

All lines build automatically from upstream — an hourly watcher mirrors
upstream moves, at most about an hour behind, one release per upstream
version:

| Channel | Tracks | Releases |
|---|---|---|
| **stable** *(default)* | newest upstream release (now 2.x) | [tags](https://github.com/eduardo191-star/opencode-bionic/releases) |
| **v1** | newest upstream 1.x release | [prereleases](https://github.com/eduardo191-star/opencode-bionic/releases?q=prerelease%3Atrue&expanded=true) |
| **dev** | upstream `dev` branch | [prereleases](https://github.com/eduardo191-star/opencode-bionic/releases?q=prerelease%3Atrue&expanded=true) |

**stable tracks whatever upstream tags newest — currently the 2.x line — so it is
the recommended start.** Still on 1.x? The **v1** channel keeps shipping 1.x
releases. Live package index:
[eduardo191-star.github.io/opencode-bionic](https://eduardo191-star.github.io/opencode-bionic/).

### Web UI

`stable` and `v1` embed the web UI in the binary, so it works offline out of the
box:

```bash
opencode serve     # prints the URL and a password
opencode pair      # or: one-time link that authenticates the browser for you
```

Open the printed `http://127.0.0.1:<port>` in any browser on the device — it is
a PWA, so "Add to home screen" gives you an app icon. Embedding it costs about
25 MB (binary 172 → 197 MB); the `dev` channel skips it to keep the hourly
rolling downloads small.

## Shared Termux packages

This signed APT repository also provides **Camoufox** and **Obscura Termux**. After configuring it, run:

```sh
pkg update
pkg install obscura
# Or: pkg install camoufox
```

For setup instructions and adding future projects, see the [shared package repository guide](termux/repository/README.md). OpenCode channels remain available as before.

## How it compares

[Hope2333/opencode-termux](https://github.com/Hope2333/opencode-termux) and
[guysoft/opencode-termux](https://github.com/guysoft/opencode-termux) also ship
native-Bionic OpenCode and both have bigger communities than this repo. What
is different here:

| | opencode-bionic | Hope2333/opencode-termux | guysoft/opencode-termux |
|---|---|---|---|
| libc | native Bionic | native Bionic | native Bionic |
| release lines | stable + v1 + dev, built automatically from upstream | v1 + v2 | v1 + v2 side-by-side |
| dev freshness | tracks upstream commits hourly | — | — |
| terminal sessions (PTY) | works, bun-pty rebuilt for Bionic | — | — |
| what you install | one self-contained .deb | one of five package families | package + wrapper + libs |
| exact pinning | by version or upstream commit via `install.sh`; apt tracks the newest per channel | — | — |

Blank cells: not verified, read their README.

## What is opencode?

An open-source, terminal-based AI coding agent — MIT-licensed and
model-agnostic (Anthropic, OpenAI, OpenRouter, local models via any
OpenAI-compatible endpoint). Developed at
[anomalyco/opencode](https://github.com/anomalyco/opencode) with prebuilt
binaries for macOS, Linux, and Windows — **but none for Android**. This repo
provides the Android line.

## Why a separate build is needed

opencode's TUI runs on [opentui](https://opentui.com), a native Zig library.
Upstream ships only glibc binaries; Android's Bionic linker rejects them.
This project assembles the three pieces that make opencode run on Bionic:

- a **Bun runtime** patched for Bionic (SELinux-safe JIT, syscall traps,
  shebang remap, FFI paths),
- **opentui rebuilt for android-arm64**, published as `@androidtui/*` npm
  packages (16 KiB-page-aligned Bionic `.so`),
- **this repo** — patch delta, version pins, release pipeline: one command
  installs a single self-contained binary.

## Termux fixes in this fork

Upstream assumes a desktop Linux: a Linux trust store, writable
`/data/local/tmp`, inotify, and a pty daemon that always starts. On Android
none of that holds. This fork carries the following, all verified against
real device logs (see `termux/patches/`):

**TLS without a proxy.** Android keeps its roots in
`/system/etc/security/cacerts` (+ the Conscrypt APEX and the user store), while
Bun trusts Linux paths. `$PREFIX/bin/opencode` is a launcher that generates a
PEM bundle from the Android store (`opencode-fix-certs`) and exports
`NODE_EXTRA_CA_CERTS` before exec'ing the binary, so no proxy or
`--insecure` workaround is needed.

**ICU 78 for the stock Bun.** Termux's `bun` links `libicui18n.so.78` /
`libicuuc.so.78`, but termux-main has moved to ICU 79 (ABI-incompatible) and no
repository carries 78 — a bare `bun` fails with
`CANNOT LINK EXECUTABLE "bun": library "libicui18n.so.78" not found`. The
`.deb` embeds a Bionic ICU 78 build under `lib/opencode/lib`, and the launcher
puts it on `LD_LIBRARY_PATH`. The same build is published standalone as
`libicu78` by `icu78.yml`.

**No pty respawn loop.** A failing `opencode-pty` used to be retried from zero
on every request — 25k+ spawns and 6.5k orphaned runtime directories in one
session. Now there is a backoff breaker (0/0/2s/10s/30s/60s) with one log line
per window.

**Bounded watcher memory.** File events were buffered in an unbounded
`PubSub`, so a slow consumer grew RAM without limit; the buffer now keeps the
newest 1024 events. `EACCES` on `/data/user/0` (never watchable from the
sandbox) is treated like `ENOENT` instead of logging an error per watch.

**Directory watches that work.** `@parcel/watcher` has no Android binding, so
every `directory` subscription ended as an empty stream: editing
`~/.config/opencode`, `AGENTS.md` or a skill never reached a running session.
Android's kernel is Linux, so the watcher now uses recursive `fs.watch`
(inotify) there and honours the same ignore list.

**No doomed self-update.** This fork builds with channel `stable`, which the
upstream update service does not serve (`HTTP 404` at every start and every
10 minutes). On Android the background check is now skipped, `/update` points
at `pkg upgrade opencode`, and an npm/bun "update" can no longer overwrite the
Bionic binary with an upstream glibc build. `opencode upgrade` refuses on
Termux (even with `--method`) and prints the package-manager command instead.

**Search tools that work on a clean install.** `glob`, `grep` and every
exploring subagent shell out to ripgrep. Upstream only publishes darwin/linux/
win32 assets, so Android fell through to `unsupported platform for ripgrep:
arm64-android` unless `rg` happened to be on PATH. The `.deb` now depends on
Termux's `ripgrep` package, the launcher guarantees `$PREFIX/bin` is on PATH
(Termux:Widget starts with a minimal one), and the binary resolves
`$PREFIX/bin/rg` explicitly with an actionable error if it is missing.
`read`, `write`, `edit` and `patch` are pure Node/JS and need no external
program.

**Correct scratch directory.** `os.tmpdir()` returns `/data/local/tmp`, which
the app sandbox cannot write. The scratch root now resolves
`TMPDIR`/`TEMP`/`TMP`/`$PREFIX/tmp` first, and the same helper is used by the
external editor, session export, debug dumps, git untracked batching and the
Claude web-search relay instead of their own `os.tmpdir()` calls.

**System files come from the prefix.** Android's `/etc` is a read-only system
image, so `$PREFIX/etc/opencode`, `$PREFIX/etc/gitconfig`, `$PREFIX/etc/shells`
and `$PREFIX/etc/passwd` are the Termux equivalents. System config discovery,
git's repository fingerprint, shell selection and `~user` expansion now read
those on Android. The launcher also exports `PREFIX` and a working `SHELL`
(Termux:Widget starts without either), so the server, its tools and every
subagent see the same environment.

**Frame rate that follows the panel.** The renderer and the animation clock
were both pinned at 60 fps, so a 120 Hz phone never painted faster than 60. The
renderer now caps frames at `OPENCODE_TUI_MAX_FPS` (default 120) while it drops
to `OPENCODE_TUI_IDLE_FPS` (default 30) when nothing moves; animations use the
whole budget and the idle screen costs nothing. `OPENCODE_TUI_FPS` still works
as the older single knob.

**Overlays fit a zoomed terminal.** Dialog widths, toast widths and the
select-list row budget were computed as `terminal - N` without a floor, so a
pinch-zoomed or very short terminal produced negative sizes. Those are clamped
now, the split-footer shrinks instead of swallowing a short screen, and Android
gets the terminal title too.

**Touch works through the mouse protocol.** The TUI already enables terminal
mouse capture by default (`mouse: true`), which is what Termux translates taps
and drags into, so tap-to-click, scrolling and pane resizing work without a
keyboard.

**Truecolor from minimal launchers.** opentui downsamples to 256 colours when
`TERM` ends in `-256color` and `COLORTERM` is missing, so a session started by
Termux:Widget, `env -i` or a detached service lost the theme's exact values.
The launcher now exports `COLORTERM=truecolor` (and `TERM=xterm-256color` when
it is entirely unset), skipping `screen`/`tmux`, where the outer terminal
decides the depth.

**The `system` theme survives odd backgrounds.** Generated from the terminal's
own palette, it indexed `defaultBackground`/`palette[0]` and scaled grays by
the background luminance. A terminal that answers only part of the OSC query
or reports pure black/white produced invalid or invisible colours (0/0 is
`NaN`, muted text vanished). The generator now falls back to black/white and
clamps the gray ramp and muted text at the extremes, so `system` stays legible
on any terminal.

**IPv4-first DNS.** Bionic has no `/etc/resolv.conf`, and carriers often
blackhole AAAA lookups. On Android the CLI sets `dns.setDefaultResultOrder
("ipv4first")` so a missing IPv6 route cannot stall a request.
`termux/fix-termux-dns.sh` writes a working `$PREFIX/etc/resolv.conf` when
none is present.

**Android is named as Android.** Tool descriptions and diagnostics used to
report "Linux" on a phone; they now say Android/Termux, and the parcel watcher
resolves the `-bionic` package name.

## Docs

- [Architecture & release pipeline](./docs/ARCHITECTURE.md)
- [Building on device / from source](./docs/BUILDING.md)

## Current pins

This channel's exact build inputs, regenerated automatically on every
release. The other channel lives on its own branch
([dev](https://github.com/eduardo191-star/opencode-bionic/tree/dev)), all sourced from
[`versions.json`](./versions.json).

<!-- versions:table -->
| Component | Version |
|---|---|
| opencode (upstream) | `2.4.2` |
| `@opentui/{core,keymap,solid}` (JS, via `@androidtui`) | `0.9.7` |
| `@androidtui/core-android-arm64` (native `.so`) | `0.9.7` |
| `bun-termux` runtime | `1.4.5-patched` ([bd-loser/bun-termux](https://github.com/bd-loser/bun-termux)) |
| `bun-pty` (Bionic pty `.so`, embedded) | `0.4.11` ([release asset](https://github.com/bd-loser/bun-termux/releases/tag/bun-pty-v0.4.11)) |
| ICU 78 runtime (Bionic, embedded in the `.deb`) | `78.1` (`libicu78`, built by [`.github/workflows/icu78.yml`](./.github/workflows/icu78.yml)) |

<!-- /versions:table -->

## FAQ

<details>
<summary><b>Root? 32-bit? Minimum Android?</b></summary>

No root, no proot, no chroot. Only aarch64 (arm64-v8a) is built, covering
essentially every Android device from the last ~7 years. Minimum: **Android
10** — the patched Bun runtime needs API 29.
</details>

<details>
<summary><b>Why not just <code>npm install -g opencode</code> in Termux?</b></summary>

Broken: opencode pulls in <code>@opentui/core</code>, whose glibc
<code>.so</code> Bionic refuses. This build substitutes the Bionic-native
<code>@androidtui/*</code> packages and compiles everything into one
self-contained binary.
</details>

<details>
<summary><b>Which LLM providers work?</b></summary>

All of upstream's: Anthropic, OpenAI, and any OpenAI-compatible endpoint
(OpenRouter, Groq, Ollama, …). Configuration is identical to upstream —
see <a href="https://opencode.ai/docs">opencode.ai/docs</a>.
</details>

<details>
<summary><b>How fast do updates land?</b></summary>

Automatically, within about an hour: upstream stable and dev activity each
trigger a matching build here (one release per upstream version).
See <a href="#channels">Channels</a>.
</details>

<details>
<summary><b>How do I install an older or specific version?</b></summary>

apt can't do it — each line's pool keeps only the newest build. Use the
release installer with an explicit version, or the `.deb` from the release:

```bash
curl -fsSL https://raw.githubusercontent.com/eduardo191-star/opencode-bionic/main/install.sh \
  | OPENCODE_VERSION=2.2.4 bash
```

Both verify before installing (`SHA256SUMS`/`sha256sum -c`). Note that apt
will then see a newer build and `pkg upgrade opencode` will move you back to
the newest one.
</details>

## Related repos

| Repo | Role |
|---|---|
| [bd-loser/bun-termux](https://github.com/bd-loser/bun-termux) | Bun runtime patched for Bionic |
| [bd-loser/opentui](https://github.com/bd-loser/opentui) | opentui android-arm64 rebuild, publishes `@androidtui/*` (fork of [anomalyco/opentui](https://github.com/anomalyco/opentui)) |

Upstream credit: [anomalyco/opencode](https://github.com/anomalyco/opencode)
and [anomalyco/opentui](https://github.com/anomalyco/opentui).

## License

MIT — same as upstream opencode. See [LICENSE](./LICENSE).
