# OpenAxis Protocol Spec

* **Status:** Draft v0.2
* **Date:** 2026-05-16

## Overview

OpenAxis is a WebSocket protocol that streams spatial-input data from a central **server** (the Rotatrix host app, owning the device hardware and the user's configuration of per-app profiles) to one or more **clients**. Clients consume input at one of two levels:

- **Raw axis streaming** — named scalar rate values delivered as high-rate frames. Currently 6 axes are produced: `vx`/`vy`/`vz` (translation rates) and `wx`/`wy`/`wz` (rotation rates). Used by LED controllers, parameter visualizers, animation rigs, debug tools, and anything that just wants gain-mapped device input.
- **OpenAxis Navigation** — computed camera or object poses suitable for direct application to a scene. Used by app plugins (Fusion, Blender, Onshape bridge) that own a viewport. Centralizing navigation in the server means every integrated app shares the same user-configured feel rather than each re-implementing axis interpretation. The server picks a **navigation mode** based on the user's resolved profile (`orbit` for rotation around a pivot, `free_camera` for walk/fly locomotion, `object` for manipulating an object instead of the camera), runs the math at up to 60 fps, and pushes poses to the client; the client provides scene state and may apply corrections. Each mode honors a set of **modifiers** that fine-tune behavior — axis locks, pan-recenter, snap behavior — set by the profile and overridable by the client via `navigation_preferences`.

Both levels share the same server-side mapping pipeline — one user configuration, one set of gain curves and axis mappings. A client can subscribe to either, both, or only the axes it cares about.

All messages are **msgpack** over WebSocket binary frames — one serialization format for everything, streaming and control alike.

### Typical session flows

The exact message sequence depends on what the client wants to consume. Two common patterns:

#### Raw axis consumer

```
  Client                                       Server (Rotatrix)
  ──────                                       ─────────────────────

  ─── hello ───────────────────────────────────►
  ◄────────────────────────────── hello_ack ───
  ─── tags ────────────────────────────────────►
  ─── subscribe ───────────────────────────────►
  ◄────────────────────────────── axes ────────

       (idle — heartbeats keep the connection alive)

  ◄────────────────────────────── motion_start ─
  ◄──────────────────── frame ×N ──────────────
  ◄────────────────────────────── motion_end ──
```

**Setup.** After `hello`, the client sends `tags` (strings like `app.fusion360`, `workspace.modeling`) to declare context, then `subscribe` listing which axes it wants. The server confirms the axis order via `axes`. Tags drive server-side **profile** resolution, which includes selecting the bindings and axis mappings.

**Idle.** The connection sits idle, kept alive by `heartbeat`.

**Motion gesture.** When the user starts a gesture — typically by entering Rotatrix ball mode via a hotkey hold (e.g. Ctrl), or by moving the ball if the trackball is configured always-on — the server emits `motion_start` and begins streaming `frame` messages with the subscribed axis values. The gesture ends when the trackball exits Rotatrix ball mode or after a user-configurable idle timeout, at which point the server emits `motion_end`. See [Motion Lifecycle](#motion-lifecycle-server--client) for the full gesture definition.

#### OpenAxis Navigation client

```
  Client                                       Server (Rotatrix)
  ──────                                       ─────────────────────

  ─── hello ───────────────────────────────────►
  ◄────────────────────────────── hello_ack ───
  ─── tags ────────────────────────────────────►
  ─── capabilities ────────────────────────────►
  ◄────────────────────────────── profile ─────

       (idle — heartbeats keep the connection alive)

  ◄────────────────────────────── motion_start ─
  ─── camera.pose (absolute) ──────────────────►
  ─── camera.pivot ────────────────────────────►
  ◄────────────── camera.pose ×N ──────────────
  ◄────────────────────────────── motion_end ──
```

**Setup.** Same as a raw axis consumer except the client sends `capabilities: ["3d"]` instead of `subscribe`, opting into OpenAxis Navigation (without this, the server won't activate it). The server's `profile` message reports the resolved navigation mode.

**Motion gesture.** `motion_start` includes a `need` list — the initial-state messages the client must send before the pose stream begins (typically `camera.pose` for the starting camera and `camera.pivot` for the orbit center). Once `need` is satisfied, the server streams computed `camera.pose` updates back at up to 60 fps until `motion_end`.

#### Combining both

A client may `subscribe` to raw axes *and* declare `capabilities: ["3d"]` — both `frame` and pose streams then flow during motion.

## Connection & Handshake

Client connects via WebSocket.

### Transport

The server listens on `ws://127.0.0.1:6607` (plaintext) by default. Native
clients (desktop plugins, CLI tools, the Python/TypeScript libraries) use this
endpoint.

Browser clients served from an `https://` origin are blocked by the
mixed-content policy from opening a `ws://` connection. For those, the server
also exposes `wss://localhost:6609` (TLS) once the user installs the shared
local certificate from the Rotatrix app ("Secure connection" panel) — the same
CA that the Onshape bridge uses. The protocol is identical on both endpoints.

### `hello` (Client → Server)

First message after the WebSocket connects. Declares the protocol version and a human-readable client name.

```javascript
{
  "type": "hello",
  "proto": "openaxis/0.2",
  "client_name": "Fusion360"
}
```

`hello` establishes the connection and protocol version.

### `hello_ack` (Server → Client)

Server's response to `hello`. Confirms the protocol version and identifies the server.

```javascript
{
  "type": "hello_ack",
  "proto": "openaxis/0.2",
  "server_name": "rotatrix-core"
}
```

### `heartbeat` (Client → Server)

```javascript
{
  "type": "heartbeat"
}
```

Client sends periodically (recommended every 1-2s). Server drops the connection if no message of any kind is received within 5 seconds (current implementation default; `openaxis_server.py:_handle_client`). During active motion, regular client messages (poses, pivots) serve as implicit heartbeats — explicit heartbeat messages are only needed during idle periods.

This ensures the server is never dependent on proper client disconnect behavior. Crashed or hung clients are detected and dropped automatically, allowing the server to reclaim input (e.g. revert to mouse mode).

### Active Client

Multiple clients may connect simultaneously, but only one — the **active client** — receives `frame`, `buttons`, `motion_start`/`motion_end`, and pose messages (`camera.pose`, `object.pose`, etc.) at a time. Exactly one input device drives exactly one app's navigation.

**The server selects the active client to satisfy the highest-priority profile.** It walks the user's profiles in priority order (`profile_order`) and, for each, tests whether any connected client's `tags` — combined with the current foreground app / button / hotkey state — make that profile match. The first profile that any connection satisfies wins, and the connection that satisfied it becomes active.

Profile triggers can be written as `and(app: Fusion360, tag: app.fusion360)` so that the `app.fusion360` client can only become active *while Fusion is focused*.

When several connections satisfy the winning profile (e.g. two windows of the same app, or multiple browser tabs behind one process), or when no profile matches any connection, the server falls back to the **most recently connected** (matching) client.

When the active client changes (a higher-priority profile becomes satisfiable, a connect, or a disconnect):

1. If the client losing control was in motion, the server sends `motion_end` to it.
2. If its buttons were non-zero, the server sends `buttons: 0` to it.
3. The newly active client takes control. If motion is ongoing, `motion_start` is sent to it.

A client that loses control stays connected but receives no streaming data until it becomes active again.

## `tags` (Client → Server)

```javascript
{
  "type": "tags",
  "tags": ["app.fusion360", "workspace.modeling", "tool.extrude"]
}
```

Tags are the universal context mechanism. Client sends a full tag set on connect (immediately after hello) and whenever anything changes. Server re-resolves the active config profile on every tag update.

Tags are free-form strings. By convention, use dot-separated namespaces for structure: `app.blender`, `workspace.modeling`, `tool.extrude`. The server matches tags against profile trigger expressions for profile resolution.

## `buttons` (Server → Client)

```javascript
{
  "type": "buttons",
  "buttons": 5         // 0b101 — buttons 1 and 3 active (bit 0 = button 1)
}
```

Sent to the **active client** whenever button state changes. Cross-cutting — applies equally to raw axis consumers and OpenAxis Navigation clients, and is independent of axis subscriptions and motion lifecycle (buttons can fire anytime, including while idle).

The button numbers are **client-specific virtual buttons** assigned by the user's profile bindings — physical hardware buttons and hotkeys are mapped to client-facing button IDs by the user's configuration. A client receiving `buttons: 5` (bitmask, 1-indexed: bit 0 = button 1) knows buttons 1 and 3 are active per *its own* configured semantics, but doesn't see which physical inputs produced them.

> **Future direction:** virtual button IDs may eventually be replaced with named action strings (e.g. `"undo"`, `"fit_view"`) so clients don't need to coordinate on numeric IDs with the user's profile.

## Raw Axis Streaming

### Axis Convention

The server uses a right-handed coordinate system: **+x right, +y up, -z forward** (+z toward the viewer).

Raw trackball input is in the ball's physical frame: **+x right, +y towards screen, +z normal to desk (up)**. The server maps from ball space to its logical convention and applies gains, dead zones, and curves via the user's configured axis map.

Axis names are open-ended strings, designed to support future expansion (raw sensor channels, named parameters, custom device channels). **Currently the server produces 6 mapped axes:** `vx`/`vy`/`vz` (translation rates, in the server's convention) and `wx`/`wy`/`wz` (rotation rates). Subscribing to any other name is permitted but yields zero values.

All axis values are **rates** — gain-scaled radians per second of the trackball (or equivalent input device). Clients integrate with `dt` from `t_us` for frame-rate-independent accumulation.

### `subscribe` (Client → Server)

```javascript
{
  "type": "subscribe",
  "axes": ["vx", "vy", "vz", "wx", "wy", "wz"]
}
```

Client declares which named axes it wants to receive. Server responds with the resolved axis order:

```javascript
{
  "type": "axes",
  "axes": ["vx", "vy", "vz", "wx", "wy", "wz"]
}
```

From this point, streaming frames contain values in this agreed order. Client can re-subscribe anytime; server sends a new `axes` confirmation.

### `frame` (Server → Client)

```javascript
{
  "type": "frame",
  "seq": 12345,
  "t_us": 1234567,
  "values": [0.1, 0.0, -0.3, 0.0, 0.5, 0.0]
}
```

Streamed at up to 60fps to clients that have subscribed to axes. Only sent during active motion (between `motion_start` and `motion_end`).

- `values`: flat float array matching the axis order from the last `axes` message.
- `seq`: monotonically increasing. Clients should drop out-of-order frames.
- `t_us`: microseconds since server start (monotonic). Clients use this for frame-rate-independent integration: `dt = (t_us - prev_t_us) / 1_000_000`, then `value * dt` per axis.

## OpenAxis Navigation

This layer centralizes navigation behavior in the server. Without it, every client would re-implement orbit, pan, and camera movement math, pivot tracking, axis locks, snap behavior, and pose integration — and each integration would feel slightly different. By doing the math once in the server (driven by the user's resolved profile), all participating apps share a consistent feel.

This includes constrained-dimensionality cases — 2D drawing surfaces, plane-locked sketch interaction, etc. — which use the same pose machinery with rotation/translation locks applied per the resolved profile.

Clients opt in via `capabilities`, the server confirms the resolved mode via `profile`, and during motion the server streams pose updates (`camera.pose`/`camera.pivot` for camera navigation, `object.pose`/`object.pivot` for object manipulation).

### `capabilities` (Client → Server)

```javascript
{
  "type": "capabilities",
  "capabilities": ["3d"]
}
```

Client opts into OpenAxis Navigation. Currently the only capability value is `"3d"` (historical name for server-side navigation). The client owns a viewport, can send camera/object state when asked, and can apply received poses. The resolved profile determines which specific services activate (camera only, camera + object, etc.).

Clients that omit this message (or send an empty list) receive raw axis streams only.

### `profile` (Server → Client)

```javascript
{
  "type": "profile",
  "mode": "orbit",
  "active": ["camera.pose", "camera.pivot"]
}
```

Sent after the server resolves a profile from the client's tags (and re-sent if the resolved mode changes).

- `mode`: the resolved navigation mode (`"orbit"`, `"walk"`, `"fly"`, `"object"`).
- `active`: the specific message types this client will receive and is expected to provide during motion. The intersection of what the resolved profile activates and what the client declared via `capabilities`. Possible values: `"camera.pose"`, `"camera.pivot"`, `"object.pose"`, `"object.pivot"`. Empty (`[]`) for clients that didn't declare `"3d"`.

Clients can use this for UI feedback (showing the active mode) or to detect misconfigured profiles (e.g. a CAD plugin seeing `active: []` when it expected camera navigation).

### Pose Representation

All poses are SE(3) as two vec3 values:

- `t`: position in world space `[x, y, z]`
- `r`: orientation as rotation vector `[rx, ry, rz]` (axis * angle, radians)

`t` and `r` are independent — `t` is in world coordinates, not rotated by `r`. Position the entity at `t`, orient it by `r`.

All poses are in the **client's coordinate system** as declared by `world_orientation`. The server never assumes a coordinate convention — it transforms at the boundary using the client's declared `forward`, `up`, and `handedness`.

**There is no protocol-defined identity orientation.** The server never constructs a pose from scratch. It receives the client's initial absolute pose at motion start, applies incremental rotations, and sends updated poses back in the same frame. This is why `motion_start` requires the client to send an absolute pose before the stream begins — the server has no notion of what `r = [0, 0, 0]` looks like for a given client.

`world_orientation` serves two purposes: (1) it defines the transformation between client and server coordinates, so all poses on the wire stay in the client's frame; (2) it tells the server which directions are "forward" and "up" for navigation behaviors (walk plane, snap targets, world-up lock).

### Scene Setup (Client → Server)

Sent on connect or whenever scene properties change.

#### `world_orientation`

```javascript
{
  "type": "world_orientation",
  "forward": [0, 0, -1],
  "up": [0, 1, 0],
  "handedness": "right"
}
```

- `forward`: defines the reference direction for axis-aligned snap targets and constrained navigation.
- `up`: world up direction.
- `handedness`: `"right"` (default) or `"left"`. Determines how the "right" axis is derived: right-handed = `forward x up`, left-handed = `up x forward`.

All poses on the wire are in the **client's coordinate system**. The server transforms at the boundary using this declaration.

Defaults to right-handed, `-z` forward, `+y` up if not sent. Used for snap-to-orientation, walk mode locomotion plane, constrained orbit, and world-up lock.

#### `translation_scale`

```javascript
{
  "type": "translation_scale",
  "mode": "viewport" | "absolute",
  "translation_scale": float | null
}
```

- **Viewport mode:** server computes translation scaling proportional to the current viewport's visible extent so that one quarter trackball turn ≈ half the viewport width — FOV-based for perspective projection, `ortho_extent`-based for orthographic. `translation_scale` is ignored.
- **Absolute mode:** `translation_scale` is the translation distance in scene units per quarter trackball turn (at base gain). Client sets this based on the working scale of the current model. *Scene units* are whatever the client's world space uses — meters, millimeters, document units, etc.; the server doesn't assume a unit.

Client override takes precedence over the resolved config profile. `translation_scale` may change per model.

#### `navigation_preferences`

```javascript
{
  "type": "navigation_preferences",
  "recenter_on_pan": false,
  "lock_pitch": false,
  "lock_yaw": false,
  "lock_roll": false,
  "lock_translation_plane": false
}
```

Client-declared navigation behavior preferences. Overrides the resolved config profile for the specified fields. Every field is optional — clients include only what they want to override. Changes take effect at the next `motion_start`.

Each preference is honored by a subset of navigation modes; preferences that don't apply to the active mode are silently ignored.

| Nav modes | Field | Default | Effect |
|---|---|---|---|
| orbit | `recenter_on_pan` | `false` | When `true`, panning moves the orbit pivot in world space (camera follows). When `false`, panning shifts the view while the pivot stays fixed in world space. |
| orbit | `lock_pitch` | `false` | When `true`, rotation around the camera-local right axis is suppressed (the view can't tilt up or down). |
| orbit | `lock_yaw` | `false` | When `true`, rotation around the camera-local up axis is suppressed (the view can't pan left or right). |
| orbit | `lock_roll` | `false` | **Preventive** — input roll (rotation around camera-local backward) is zeroed before integration; any tilt in the initial pose is preserved. |
| free_camera, walk, fly | `lock_roll` | free_camera: `true`<br>walk: `true`<br>fly: `false` | **Corrective** — the camera is re-orthogonalized against world up every step, snapping any existing tilt back upright. |
| free_camera, walk, fly | `lock_translation_plane` | free_camera: `true`<br>walk: `true`<br>fly: `false` | When `true`, translation is constrained to the world horizontal plane (perpendicular to world up). Vertical motion requires client-side relative correction. |

Combining `lock_pitch`, `lock_yaw`, and `lock_roll` under `orbit` mode gives a pan + zoom navigation suitable for 2D viewports (e.g. Onshape drawings) — rotation inputs are inert and only translation/zoom axes drive motion.

Additional preference fields may be added in future versions following the same pattern: optional, mode-scoped, silently ignored where not applicable.

### Motion Lifecycle (Server → Client)

A **motion gesture** is the user-facing interaction window during which axis frames and pose updates flow. The server decides when a gesture begins and ends based on the user's configuration:

- **Hotkey-gated** — most users bind a hotkey (e.g. holding Ctrl) that puts the trackball into Rotatrix ball mode. A gesture begins when Rotatrix ball mode is entered.
- **Always-on** — some users configure the trackball to always be in Rotatrix ball mode; a gesture begins on the first ball motion.

A gesture ends in one of two ways:

- **Mode exit** — the trackball returns to mouse mode (e.g. the user releases the hotkey). The gesture ends immediately.
- **Idle timeout** — no ball motion for a user-configurable period (default 1s). Brief pauses within a gesture do not end it; only crossing the threshold does.

After either, the next gesture starts on the next entry to Rotatrix ball mode (or, for always-on configurations, on the next ball motion after idle).

#### `motion_start`

```javascript
{
  "type": "motion_start",
  "need": ["camera.pose", "camera.pivot"]
}
```

Sent to the **active client** when a gesture begins.

`need` lists the specific state the server requires before it can start streaming poses. Possible values: `"camera.pose"`, `"camera.pivot"`, `"object.pose"`, `"object.pivot"`. Empty `need` (`[]`) means no initial state is required (axis-only clients).

**The two streams have independent readiness:**

- **Axis frames** start immediately with `motion_start`. No prerequisites — the subscription was already established.
- **3D pose streams** are blocked until the client sends all items listed in `need`.

A client that subscribes to axes *and* declares camera capabilities gets `motion_start`, immediately starts receiving `frame` messages, and once it sends the required initial state, also starts receiving `camera.pose` messages.

#### `motion_end`

```javascript
{
  "type": "motion_end"
}
```

`motion_end` stops both streams. Client should hide any visual indicators (pivot markers, etc.).

### Camera Messages (Bidirectional)

#### `camera.pose`

```javascript
{
  "type": "camera.pose",
  "t": [x, y, z],
  "r": [rx, ry, rz],
  "mode": "absolute" | "relative",
  "fov": float | null,
  "ortho_extent": float | null
}
```

| Sender | Mode | Meaning |
|--------|------|---------|
| Client | absolute | Initial state at motion start, or hard override (teleport, bookmark) |
| Client | relative | Correction delta (ground snap, collision clamp) |
| Server | absolute | Computed camera pose — the motion stream (up to 60fps) |

`fov` (radians) or `ortho_extent` (scene units, vertical extent): client sends one or the other to indicate perspective or orthographic projection. Server uses whichever is present for viewport-proportional translation scaling.

- **Perspective:** client includes `fov` on initial pose and when FOV changes. Server omits it in the motion stream (zoom moves the camera, FOV stays constant).
- **Orthographic:** client includes `ortho_extent` on initial pose. Server includes `ortho_extent` in the motion stream because zoom changes the extent, not the camera position.

#### `camera.pivot`

```javascript
{
  "type": "camera.pivot",
  "point": [x, y, z]
}
```

| Sender | Meaning |
|--------|---------|
| Client | Initial pivot at motion start. Updated on selection change, raycast, or any app-driven reason. |
| Server | Pivot moved by server (e.g. pan in orbit mode shifts the pivot). |

Mid-motion pivot updates preserve the camera's world-space position — the new pivot replaces the old, with orbit distance and screen anchor recomputed to match. The camera doesn't jump, but the orbit radius may change instantly.

### Object Messages (Bidirectional)

#### `object.pose`

```javascript
{
  "type": "object.pose",
  "t": [x, y, z],
  "r": [rx, ry, rz],
  "mode": "absolute" | "relative"
}
```

Same semantics as `camera.pose`. No `fov` or `ortho_extent` fields.

#### `object.pivot`

```javascript
{
  "type": "object.pivot",
  "point": [x, y, z]
}
```

Same semantics as `camera.pivot`.

### Navigation Modes

Selected by the resolved config profile based on tags. No explicit mode API.

- **Orbit** — rotation around pivot, pan shifts view. Optionally moves pivot when `recenter_on_pan` is `true`. Rotation axes can be individually constrained via `lock_pitch`/`lock_yaw`/`lock_roll`; locking all three turns orbit into a pan + zoom (2D-style) navigation.
- **Walk** — translation constrained to locomotion plane (perpendicular to world up). Constant height unless client sends relative correction. Default locks: `lock_roll=true`, `lock_translation_plane=true`; both client-overridable.
- **Fly** — translation along current look direction. No plane constraint. Default locks: `lock_roll=false`, `lock_translation_plane=false`; both client-overridable.
- **Object manipulation** — applies motion to object pose instead of camera.

## Message Summary

| Message | Sender | Purpose |
|---------|--------|---------|
| `hello` | Client | Connection initiation, declares protocol version |
| `hello_ack` | Server | Connection acknowledgment, confirms protocol version |
| `heartbeat` | Client | Keepalive (server drops silent clients) |
| `tags` | Client | Context for profile resolution |
| `capabilities` | Client | Declare supported 3D services (camera, object) |
| `subscribe` | Client | Declare desired axes |
| `axes` | Server | Confirm axis order |
| `profile` | Server | Resolved navigation mode and active services |
| `frame` | Server | Axis data stream (up to 60fps) |
| `buttons` | Server | Button state changes (active client only) |
| `world_orientation` | Client | Coordinate system: forward, up, handedness |
| `translation_scale` | Client | Viewport vs absolute scaling |
| `navigation_preferences` | Client | Navigation behavior overrides (recenter_on_pan, lock_pitch/yaw/roll, lock_translation_plane) |
| `motion_start` | Server | Gesture begins (active client only); `need` lists required initial state for 3D services |
| `motion_end` | Server | Gesture ends (active client only) — stops axis and pose streams |
| `camera.pose` | Both | Camera SE(3) + optional FOV / ortho extent |
| `camera.pivot` | Both | Camera orbit pivot |
| `object.pose` | Both | Object SE(3) |
| `object.pivot` | Both | Object manipulation pivot |
