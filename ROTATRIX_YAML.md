# Rotatrix YAML Configuration

Server-side Rotatrix configuration that pairs with the `rotatrix-gestures` client.
It maps ball rotation to scroll/zoom outputs and defines the profile that routes
input to the client (matched on `tag:client.trackpad-emulator`).

## Axis Map

```yaml
  gesture_scroll:
    wx: {output: -ty, osd: -ty}
    wy: {output: tx, osd: tx}
    wz: {output: -zoom, osd: -zoom}
    axis_dominance: hard_decouple_snap_axis
```

## Profile

```yaml
gesture_emulation:
    triggers: ['tag:client.trackpad-emulator']
    ball_mode: mouse
    bindings:
    - name: Gesture Scroll
      triggers: ['btn:2']
      ball_mode: rotatrix
      axis_map: gesture_scroll
```
