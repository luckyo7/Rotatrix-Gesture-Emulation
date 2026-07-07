# OpenAxis Navigation Behavior Spec

* **Status:** Draft v0.2
* **Date:** 2026-05-22
* **Companion to:** [`SPEC.md`](SPEC.md)

## Purpose

`SPEC.md` is the **wire contract** — the bytes on the WebSocket. This document
is the **OpenAxis Navigation client-behavior contract** — how an integration
that owns a viewport and opts in with `capabilities: ["3d"]` (Fusion, Blender,
FreeCAD, Onshape, …) should *behave* so the experience is consistent across
integrations.

It exists because the wire protocol deliberately says nothing about how a client
picks a pivot, reads its camera, chooses a navigation mode, or surfaces
settings. This spec pins down the *desired* behavior without expanding the
protocol.

## 1. Division of labor

Navigation is split between two owners:

- **The server profile** owns the *feel* and runs the *math*. The user
  configures, once, how gestures map to navigation (orbit, pan, snap), the axis
  gains and curves, and which mode each context resolves to; the server does the
  orbit/pan/dolly computation from there.
- **The client** owns the *viewport*. It reads the live document into the values
  the math needs — world orientation, camera pose, projection, the pivot point —
  sends them, and applies the poses the server streams back. It also tells the
  server anything about the current document the profile can't know (e.g. "this
  is a 2D drawing" → constrain rotation), through tags and navigation
  preferences.

*How* the client produces those values lives entirely client-side — it never
crosses the wire, and the server has no part in it. Pivot selection is the
clearest case: the strategy (raycast, selection, fallbacks) runs in the client,
and only the resulting point is sent. Making that client-side logic consistent
across integrations — within the limits each implementation kind allows (§2) —
is exactly what the rest of this spec is for.

## 2. Implementation kinds

How an integration is built determines what it *can* do. Two kinds:

- **In-app plugin** — code that runs inside the app's own runtime, in its native
  plugin language (Python for Fusion, Blender, FreeCAD; C# for SOLIDWORKS,
  Inventor). Full in-app API: cursor, custom overlays, in-viewport UI, scene
  queries.
- **Bridge** — runs host-side; the app's *own built-in* input support connects
  to a server we present that speaks an alternative WebSocket protocol it
  already expects (this is how Onshape connects). We ship no code into the app,
  so capabilities are bounded by that protocol's API.

## 3. World orientation

- **MUST** send `world_orientation` (forward, up, handedness) before the first
  pose.
- **MUST** report the document's *actual* orientation. A fixed-convention host
  (Blender Z-up; Onshape Y-up) **MAY** hardcode that constant; a host with a
  user-definable Front (ViewCube, view rotation) **MUST** read it from the host
  API.
- Where the Front is user-definable, **SHOULD** re-query at each `motion_start`
  (caching it for the session is wrong if the user can change it). Fixed-
  convention hosts may send once.

## 4. Projection

An absolute `camera.pose` carries exactly one of `fov` (perspective) or
`ortho_extent` (orthographic).

- **MUST** send `fov` (radians) on the initial pose when perspective, or
  `ortho_extent` (vertical extent) when orthographic.
- **MUST NOT** send an absolute `camera.pose` with neither — the server can't
  scale translation or determine projection.

## 5. Navigation modes

Navigation runs in one of two modes — **Orbit** (§6) and **Free Camera** (§7).
The server resolves which from the **profile** using the client's `tags` plus any
other configured triggers — buttons, hotkeys, the active application — and
confirms it back via `profile`. Some examples:

- Blender's Orbit/Free-Camera toggle in the Rotatrix UI adds a tag; the default
  Blender profile uses it to select orbit vs free camera.
- Another Blender profile cycles a button (btn3+btn4) through the modes instead.
- Most profiles (Fusion, Inventor, FreeCAD, Onshape) only ever resolve to orbit.

Each mode honors its own navigation preferences (§6.5, §7); a value set for one
mode must not leak into another.

## 6. Orbit

The camera revolves around a **pivot point**. Rotation orbits the pivot, panning
shifts the view, and zoom dollies in and out (optionally relative to the pivot).
This is the default for CAD and inspection. A good pivot keeps what you care
about on screen as you rotate; a bad one swings it out of frame — so most of this
section is about choosing it well. At the start of each gesture the client picks
the pivot from the live scene and sends it to the server.

### 6.1 Pivot sources, in priority order

A client tries its supported sources top to bottom and takes the first hit; rows
that miss — or that the host can't provide — fall through to the next.

| Source | Description |
|---|---|
| Locked pivot | An explicit user lock (§6.4); overrides everything below. |
| Cursor raycast, selection-filtered | Point under the cursor, restricted to selected geometry. |
| Screen-center raycast, selection-filtered | Point at screen center, restricted to selected geometry. |
| Selection extents center | Center of the current selection's bounding box. |
| Cursor raycast | Point under the cursor, on any geometry. |
| Screen-center raycast | Point at screen center, on any geometry. |
| Last-used | The pivot resolved on the previous gesture, if any. |

If none of the above resolve, a **fallback** is used. Unlike the sources above,
this is a single configured choice (§8), not a chain — exactly one applies, and
it always resolves. The default is model center:

| Fallback | Description |
|---|---|
| Model center | Center of the whole model's bounding box. |
| View target | The camera's current target — a point set an arbitrary distance in front of the eye. |
| 3D cursor | A user-placed scene point, where the host has one (e.g. Blender). |
| World origin | `(0, 0, 0)`. |

### 6.2 Raycasting

Several sources above raycast into the scene. The point is to orbit around *what
the user is looking at* — the surface under the cursor or at screen center — 
minimizing the movement caused by rotation and improving controllability.
Without it, the camera spins around an arbitrary center and the object of interest
swings out of frame.

A hit is the **nearest visible surface**: solid/surface geometry, and — where
the host exposes them — the active sketch plane (in sketch mode) and visible
construction/datum planes, each clipped to its visible bounds. Closest wins
(back-faces of solids are skipped).

> **Proposed — under consideration.** A *pivot-on-component* option: resolve a
> raycast hit to the bounding-box center of the struck body/component instead of
> the surface point, for orbiting a whole part you point at without selecting it.
> Default would stay the surface point; available where the host exposes the hit
> entity and its bounds, and a candidate for the in-viewport toggles (§8).

### 6.3 Lifecycle

- **MUST** compute the pivot at `motion_start` (when `need` includes
  `camera.pivot`) and send it to begin receiving the pose stream.
- **MUST** accept and apply mid-motion `camera.pivot` updates from the server
  (mainly, when recentering on pan).
- **SHOULD NOT** recompute mid-gesture from changing selection/cursor — fixed at
  gesture start unless the server moves it.

### 6.4 Lock  *(where the app gives us in-viewport UI)*

- **SHOULD** offer "Lock pivot to selection" / "Clear pivot lock"; a locked
  pivot overrides the chain.
- While locked, **MUST** force `recenter_on_pan` off so the point can't drift.
- **SHOULD** clear cached/last-used and locked pivot on document switch. Where
  there's no document-change event, a heuristic (e.g. model-extents change) is
  acceptable.

### 6.5 Preferences

- `recenter_on_pan` — when set, panning carries the pivot along (the camera
  follows); otherwise the view shifts and the pivot stays put. Forced off while a
  pivot is locked (§6.4).
- `lock_pitch` / `lock_yaw` / `lock_roll` — suppress individual rotation axes.
  **Locking all three is how 2D navigation works**: rotation is off and orbit
  collapses to pan + zoom. A client sends it where it can tell a drawing from a 3D
  document *and* the host lets it read/write the 2D view (Onshape does this for
  drawing tabs via its built-in 3Dconnexion bridge). A client switching back to a
  3D document must send the locks as `false` to clear them — the server preserves
  preference fields it doesn't receive, so omitting them would leave rotation
  locked.

  An in-app plugin learns the document kind and sends these *in response to*
  `motion_start`, after the server has already created its navigation engine for
  the gesture. The server applies a live `navigation_preferences` update to the
  running engine, so locks sent this way take effect in the *same* gesture (not
  the next one) — provided they arrive before `camera.pose`/`camera.pivot`, which
  the wire order guarantees.

## 7. Free Camera

First-person locomotion: the camera moves through the scene and looks around,
with no pivot. Its feel is set by:

- `lock_roll` — keep-upright. Re-orthogonalizes against world up each step so the
  horizon stays level (walk-like); off lets the camera bank (fly-like).
- `lock_translation_plane` — confine movement to the horizontal plane (walk) vs.
  free movement along the look direction (fly).
- `translation_scale: absolute` — the model's working scale, so locomotion speed
  matches the scene. (Orbit leaves translation scaling at the viewport default.)

## 8. Visual feedback & in-app actions

### Pivot indicator

A client **SHOULD** show a pivot indicator during motion if possible, as it helps the user understand the rotation control.

The recommended appearance is a green `(0,1,0)` filled disc at the
pivot with a black outline annulus (~40% of the radius), constant apparent size
(~8 px), camera-facing, depth-tested with show-through (solid in front of
geometry, ~20% opacity behind).

The indicator SHOULD appear at `motion_start`, and be removed at `motion_end`.

### In-app actions

Where the app gives us in-viewport UI, high-frequency contextual actions belong
in the viewport and **SHOULD** be button-bindable: lock/clear pivot, toggling
whether selection drives the pivot, and mode switch.

### Settings UX & config home

Clients **MAY** expose configuration that should follow the following names and defaults.

| Knob | Type | Default | Owner |
|---|---|---|---|
| Pivot sources | multi-select of the supported sources | all on | client |
| Pivot priority | order | canonical (§6.1), not user-reorderable | client |
| Pivot fallback | model-center \| view-target \| origin (\| 3D-cursor) | model-center | client |
| Show pivot indicator | bool | on | client |

The only contested ordering in §6.1 is cursor-vs-selection; rather than a
reorder UI, integrations **MAY** expose a single `primary pivot: cursor |
selection` toggle.

- In-app plugins **MAY** host settings in-app; if so, knob names, grouping, and
  defaults **MUST** match the standardized set below.
- Bridges (no in-viewport UI) put settings in the Rotatrix host app.

## 9. Wishlist (wanted, not yet anywhere)

Things we'd like but no integration implements today:

- **Optional global config push to in-app plugins** via the `ext` channel, so
  in-app plugins could read host-owned config like bridges do. Deferred — the
  standardized-knobs approach (§8) delivers consistency without it.