# Rotatrix → macOS Trackpad Gesture Emulation

A native Swift client that connects to the **Rotatrix / OpenAxis** server and turns
trackball roll into a macOS **trackpad two-finger pan** gesture:

| Trackball motion | macOS gesture |
|---|---|
| Roll the ball (two axes) | Two-finger pan (native pixel scroll) |

It consumes the OpenAxis **raw axis stream** (`vx/vy/vz`, `wx/wy/wz` rates),
integrates them frame-rate-independently, and synthesizes real CoreGraphics
trackpad events — so overscroll / rubber-banding / swipe-between-pages behave the
way they do with a real Magic Trackpad.

## How it works

```
Rotatrix (server, ws://127.0.0.1:6607)
        │  hello_ack / axes / motion_start / frame×N / motion_end   (msgpack)
        ▼
OpenAxisClient ── integrates rate·dt per axis ──► GestureSynth ──► CGEvent
                                                                   └─ type 22 scroll + type 29 gesture  (pan)
```

Source layout (`Sources/rotatrix-gestures/`):

- **`MessagePack.swift`** — tiny dependency-free msgpack encode/decode (only the
  subset OpenAxis uses).
- **`OpenAxisClient.swift`** — WebSocket client: handshake, `tags`, `subscribe`,
  heartbeats, motion lifecycle, out-of-order frame rejection, auto-reconnect.
- **`GestureSynth.swift`** — CoreGraphics event synthesis for two-finger pan, with
  gesture phase tracking and sub-pixel accumulation.
- **`Config.swift`** — all tunables (axis map, gain, inversion).
- **`main.swift`** — CLI args, Accessibility check, signal handling.

There are **no external dependencies** — it builds with the stock Swift toolchain.

## Build

```sh
swift build -c release
# binary at: .build/release/rotatrix-gestures
```

## Grant Accessibility permission (required)

Synthesizing input events requires Accessibility permission. Without it, macOS
**silently drops** the events (the app runs but nothing moves).

- System Settings → Privacy & Security → **Accessibility** → add the binary
  (`.build/release/rotatrix-gestures`) **or** the terminal app you launch it from,
  and enable the toggle.

The program prints a warning at startup if permission is missing. `--monitor`
mode does **not** need this permission (it only reads).

## First run: calibrate the axis mapping

The exact axis the server emits for *ball-roll* depends on **your Rotatrix
profile**, so confirm it before trusting the defaults:

```sh
.build/release/rotatrix-gestures --monitor
```

Then, with this client active (see below), roll the ball and watch which axes move:

```
frame dt=0.0181s  vx=+1.0000  vy=+0.0000  vz=+0.0000  wx=+0.0000  wy=+0.0000  wz=+0.0000
```

- The axis that moves when you **roll left/right** → `panXAxis`
- The axis that moves when you **roll up/down** → `panYAxis`

Put those in a config file (copy `config.example.json`) and run for real:

```sh
.build/release/rotatrix-gestures --config config.json
```

Defaults assume `panXAxis=vx`, `panYAxis=vy` (the common trackball mapping: the two
roll axes → horizontal + vertical translation). If a direction feels backwards,
flip `invertPanX` / `invertPanY`.

## Rotatrix profile (making this client "active")

Per the OpenAxis spec, only the **active client** receives `motion_start` / `frame`
messages, and the server picks it by matching a **profile** against the client's
`tags`. This client sends `tags: ["app.macos", "client.trackpad-emulator"]` by
default (override in config).

In the Rotatrix app, create/enable a profile whose trigger matches one of those
tags (e.g. `tag: client.trackpad-emulator`) so that entering ball mode routes
input to this client. If `--monitor` connects and subscribes but you never see
`motion_start` / frames while using the ball, the profile isn't matching (or the
ball isn't in Rotatrix ball mode).

## Configuration reference

| Key | Default | Meaning |
|---|---|---|
| `url` | `ws://127.0.0.1:6607` | OpenAxis server WebSocket URL |
| `clientName` | `macOS Trackpad Emulator` | Name reported in `hello` |
| `tags` | `["app.macos","client.trackpad-emulator"]` | Context tags for profile matching |
| `panXAxis` / `panYAxis` | `vx` / `vy` | Axes driving horizontal / vertical pan |
| `panGain` | `900.0` | Pixels of pan per integrated axis unit |
| `deadzone` | `0.0002` | Ignore per-frame values below this (jitter) |
| `invertPanX` | `false` | Flip horizontal pan direction |
| `invertPanY` | `true` | Flip vertical pan direction (default drives `-vy`) |
| `heartbeatInterval` | `1.5` | Seconds between idle heartbeats |
| `reconnectDelay` | `2.0` | Reconnect backoff after a drop |

## Run as a background service (launchd)

To have it start automatically at login and stay running, install it as a per-user
**LaunchAgent**:

```sh
packaging/install.sh
```

This builds the release binary, copies it and a config to
`~/Library/Application Support/RotatrixGestures/`, writes
`~/Library/LaunchAgents/com.rotatrix.gestures.plist`, and loads it. Logs go to
`~/Library/Logs/rotatrix-gestures.{out,err}.log`.

> **Grant Accessibility to the *installed* binary**, not your terminal:
> `~/Library/Application Support/RotatrixGestures/rotatrix-gestures`. Add it under
> System Settings → Privacy & Security → Accessibility, then restart the service
> (below). Rebuilding/reinstalling changes the binary, so you may need to re-grant.

Manage it:

```sh
launchctl kickstart -k gui/$(id -u)/com.rotatrix.gestures   # restart (after granting Accessibility, or a config change)
launchctl bootout      gui/$(id -u)/com.rotatrix.gestures   # stop
launchctl print        gui/$(id -u)/com.rotatrix.gestures   # status
packaging/uninstall.sh            # remove the service (add --purge to also delete binary/config/logs)
```

Edit settings in `~/Library/Application Support/RotatrixGestures/config.json`, then
`kickstart -k` to apply. The service auto-reconnects, so it's fine for it to be
running before Rotatrix starts.

## CLI

```
rotatrix-gestures [--config <path>] [--url <ws-url>] [--monitor]
  --config <path>   Load JSON settings (see config.example.json)
  --url <ws-url>    Override server URL
  --monitor         Print live axis frames instead of emitting gestures
  -h, --help        Help
```

## Troubleshooting

- **Nothing moves, no warning** — you're probably not the active client. Check the
  Rotatrix profile/tag matching; confirm frames arrive with `--monitor`.
- **Nothing moves, "Accessibility not granted" warning** — grant Accessibility
  permission (above).
- **Pan too fast / slow** — adjust `panGain`.
- **A direction is reversed** — set the matching `invert*` flag.
