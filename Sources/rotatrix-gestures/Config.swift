//
//  Config.swift
//  rotatrix-gestures
//
//  User-tunable configuration. Everything here has a sensible default so the
//  program runs with no config file; a JSON file (see `config.example.json`)
//  can override any field. Because the exact axis that the Rotatrix profile
//  emits for ball-roll depends on the user's server-side profile, the axis
//  mapping is data, not code — run with `--monitor` to see which axes move and
//  adjust `panXAxis` / `panYAxis` accordingly.
//

import Foundation

struct Config: Decodable {

    // MARK: Connection

    /// WebSocket endpoint of the Rotatrix / OpenAxis server.
    var url: String = "ws://127.0.0.1:6607"
    /// Human-readable name reported to the server in `hello`.
    var clientName: String = "macOS Trackpad Emulator"
    /// Protocol version string sent in `hello`.
    var proto: String = "openaxis/0.2"
    /// Context tags for server-side profile resolution. The user must have a
    /// Rotatrix profile whose trigger matches (at least) one of these so that
    /// this client can become the active client and receive frames.
    var tags: [String] = ["app.macos", "client.trackpad-emulator"]
    /// Seconds between heartbeats while idle.
    var heartbeatInterval: Double = 1.5
    /// Reconnect backoff (seconds) if the connection drops.
    var reconnectDelay: Double = 2.0

    // MARK: Axis mapping
    //
    // Which named OpenAxis axis drives each pan direction. Defaults assume the
    // common trackball mapping: the two roll axes become vx (horizontal) and vy
    // (vertical) translation. Verify with `--monitor` and change these if your
    // profile maps differently. The server produces vx/vy/vz and wx/wy/wz.

    /// Axis driving horizontal pan (two-finger left/right scroll).
    var panXAxis: String = "vx"
    /// Axis driving vertical pan (two-finger up/down scroll).
    var panYAxis: String = "vy"

    // MARK: Gains & feel

    /// Screen pixels of pan per unit of integrated axis value (rate * dt).
    /// The server already gain-scales its axes, so this is a final feel knob.
    var panGain: Double = 900.0
    /// Ignore per-frame integrated axis values whose magnitude is below this,
    /// to suppress sensor jitter when the ball is nearly still.
    var deadzone: Double = 0.0002

    // MARK: Direction

    var invertPanX: Bool = false
    var invertPanY: Bool = true

    // MARK: Loading

    /// The full set of axes to subscribe to. Always all six so `--monitor`
    /// shows everything and remapping never requires a re-subscribe.
    static let allAxes = ["vx", "vy", "vz", "wx", "wy", "wz"]

    static func load(path: String?) throws -> Config {
        guard let path else { return Config() }
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let decoder = JSONDecoder()
        return try decoder.decode(Config.self, from: data)
    }
}

// Custom decoding so that any omitted key falls back to its default. Swift's
// synthesized Decodable throws `keyNotFound` for missing keys even when the
// property has a default, which would make every partial config file fail.
// Declaring this in an extension preserves the memberwise initializer used by
// `Config()` below.
extension Config {
    private enum CodingKeys: String, CodingKey {
        case url, clientName, proto, tags, heartbeatInterval, reconnectDelay
        case panXAxis, panYAxis, panGain, deadzone, invertPanX, invertPanY
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var cfg = Config() // start from all defaults, override only present keys
        if let v = try c.decodeIfPresent(String.self, forKey: .url) { cfg.url = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .clientName) { cfg.clientName = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .proto) { cfg.proto = v }
        if let v = try c.decodeIfPresent([String].self, forKey: .tags) { cfg.tags = v }
        if let v = try c.decodeIfPresent(Double.self, forKey: .heartbeatInterval) { cfg.heartbeatInterval = v }
        if let v = try c.decodeIfPresent(Double.self, forKey: .reconnectDelay) { cfg.reconnectDelay = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .panXAxis) { cfg.panXAxis = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .panYAxis) { cfg.panYAxis = v }
        if let v = try c.decodeIfPresent(Double.self, forKey: .panGain) { cfg.panGain = v }
        if let v = try c.decodeIfPresent(Double.self, forKey: .deadzone) { cfg.deadzone = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .invertPanX) { cfg.invertPanX = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .invertPanY) { cfg.invertPanY = v }
        self = cfg
    }
}
