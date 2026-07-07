//
//  OpenAxisClient.swift
//  rotatrix-gestures
//
//  Speaks the OpenAxis raw-axis-streaming protocol (SPEC.md) to the Rotatrix
//  server and drives GestureSynth from the incoming frames.
//
//  Flow:  hello -> hello_ack -> tags -> subscribe -> axes -> (idle w/ heartbeats)
//         -> motion_start -> frame xN -> motion_end -> ...
//
//  All protocol state and gesture emission happen on a single serial queue so we
//  never race between the receive callback, the heartbeat timer and reconnects.
//

import Foundation

final class OpenAxisClient: NSObject {

    private let config: Config
    private let synth: GestureSynth
    private let monitor: Bool

    private let queue = DispatchQueue(label: "com.rotatrix.openaxis")
    private var session: URLSession!
    private var task: URLSessionWebSocketTask?
    private var heartbeat: DispatchSourceTimer?
    private var closed = false

    // Axis stream state
    private var axisIndex: [String: Int] = [:]
    private var prevTus: Int64?
    private var lastSeq: Int64 = -1
    private var inMotion = false

    init(config: Config, synth: GestureSynth, monitor: Bool) {
        self.config = config
        self.synth = synth
        self.monitor = monitor
        super.init()
        self.session = URLSession(configuration: .default)
    }

    // MARK: - Lifecycle

    func start() {
        queue.async { self.connect() }
    }

    /// Cleanly end any active gesture and tear down. Safe to call from a signal
    /// handler context via the queue.
    func shutdown() {
        queue.sync {
            closed = true
            synth.endAll()
            heartbeat?.cancel()
            heartbeat = nil
            task?.cancel(with: .goingAway, reason: nil)
            task = nil
        }
    }

    private func connect() {
        guard !closed else { return }
        guard let url = URL(string: config.url) else {
            log("Invalid URL: \(config.url)")
            return
        }
        log("Connecting to \(url.absoluteString) ...")
        let task = session.webSocketTask(with: url)
        self.task = task
        task.resume()

        send(.map([("type", .string("hello")),
                   ("proto", .string(config.proto)),
                   ("client_name", .string(config.clientName))]))

        startHeartbeat()
        receiveLoop()
    }

    private func scheduleReconnect() {
        guard !closed else { return }
        heartbeat?.cancel()
        heartbeat = nil
        // Reset per-connection state.
        axisIndex.removeAll()
        prevTus = nil
        lastSeq = -1
        inMotion = false
        synth.endAll()
        log("Reconnecting in \(config.reconnectDelay)s ...")
        queue.asyncAfter(deadline: .now() + config.reconnectDelay) { self.connect() }
    }

    // MARK: - Sending

    private func send(_ value: MPOut) {
        guard let task else { return }
        let data = MessagePack.encode(value)
        task.send(.data(data)) { [weak self] error in
            guard let self, let error else { return }
            self.queue.async {
                self.log("Send failed: \(error.localizedDescription)")
                self.scheduleReconnect()
            }
        }
    }

    private func startHeartbeat() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + config.heartbeatInterval,
                       repeating: config.heartbeatInterval)
        timer.setEventHandler { [weak self] in
            self?.send(.map([("type", .string("heartbeat"))]))
        }
        timer.resume()
        heartbeat = timer
    }

    // MARK: - Receiving

    private func receiveLoop() {
        task?.receive { [weak self] result in
            guard let self else { return }
            self.queue.async {
                switch result {
                case let .failure(error):
                    self.log("Receive failed: \(error.localizedDescription)")
                    self.scheduleReconnect()
                case let .success(message):
                    self.handle(message)
                    self.receiveLoop()
                }
            }
        }
    }

    private func handle(_ message: URLSessionWebSocketTask.Message) {
        let data: Data
        switch message {
        case let .data(d): data = d
        case let .string(s): data = Data(s.utf8)  // protocol is binary, but be lenient
        @unknown default: return
        }
        do {
            let msg = try MessagePack.decode(data)
            dispatch(msg)
        } catch {
            log("Decode error: \(error)")
        }
    }

    // MARK: - Message dispatch

    private func dispatch(_ msg: MP) {
        guard let type = msg.messageType else { return }
        switch type {
        case "hello_ack":
            let server = msg["server_name"]?.stringValue ?? "?"
            log("Connected to server '\(server)' (proto \(msg["proto"]?.stringValue ?? "?"))")
            send(.map([("type", .string("tags")),
                       ("tags", .array(config.tags.map { .string($0) }))]))
            send(.map([("type", .string("subscribe")),
                       ("axes", .array(Config.allAxes.map { .string($0) }))]))

        case "axes":
            if let axes = msg["axes"]?.arrayValue?.compactMap({ $0.stringValue }) {
                axisIndex = Dictionary(uniqueKeysWithValues: axes.enumerated().map { ($1, $0) })
                log("Subscribed. Axis order: \(axes.joined(separator: ", "))")
            }

        case "profile":
            // Raw-axis client: informational only.
            if let mode = msg["mode"]?.stringValue { log("Server profile mode: \(mode)") }

        case "motion_start":
            inMotion = true
            prevTus = nil
            synth.endAll() // ensure a clean slate for the new gesture
            if monitor { log("--- motion_start ---") }

        case "frame":
            handleFrame(msg)

        case "motion_end":
            inMotion = false
            prevTus = nil
            synth.endAll()
            if monitor { log("--- motion_end ---") }

        case "buttons":
            if monitor { log("buttons: \(msg["buttons"]?.intValue ?? 0)") }

        default:
            break
        }
    }

    private func handleFrame(_ msg: MP) {
        guard let values = msg["values"]?.arrayValue else { return }

        // Drop out-of-order frames.
        if let seq = msg["seq"]?.intValue {
            if seq <= lastSeq { return }
            lastSeq = seq
        }

        // Frame-rate-independent integration using the monotonic microsecond clock.
        let tus = msg["t_us"]?.intValue ?? 0
        let dt: Double
        if let prev = prevTus {
            dt = Double(tus - prev) / 1_000_000.0
        } else {
            dt = 0 // first frame of a motion: establish the time baseline only
        }
        prevTus = tus

        if monitor {
            logFrame(values: values, dt: dt)
            return
        }
        guard dt > 0 else { return }

        let dx = applyDeadzone(value(values, config.panXAxis) * dt)
        let dy = applyDeadzone(value(values, config.panYAxis) * dt)

        let panX = dx * config.panGain * (config.invertPanX ? -1 : 1)
        let panY = dy * config.panGain * (config.invertPanY ? -1 : 1)
        synth.pan(dxPixels: panX, dyPixels: panY)
    }

    // MARK: - Helpers

    private func value(_ values: [MP], _ axis: String) -> Double {
        guard let idx = axisIndex[axis], idx < values.count else { return 0 }
        return values[idx].doubleValue ?? 0
    }

    private func applyDeadzone(_ v: Double) -> Double {
        abs(v) < config.deadzone ? 0 : v
    }

    private func logFrame(values: [MP], dt: Double) {
        let ordered = axisIndex.sorted { $0.value < $1.value }
        let parts = ordered.map { name, idx -> String in
            let v = idx < values.count ? (values[idx].doubleValue ?? 0) : 0
            return String(format: "%@=%+.4f", name, v)
        }
        log(String(format: "frame dt=%.4fs  %@", dt, parts.joined(separator: "  ")))
    }

    private func log(_ s: String) {
        FileHandle.standardError.write(Data((s + "\n").utf8))
    }
}
