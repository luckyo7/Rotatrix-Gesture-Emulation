//
//  main.swift
//  rotatrix-gestures
//
//  Entry point. Parses arguments, loads config, verifies Accessibility
//  permission, then runs the OpenAxis client until interrupted.
//

import ApplicationServices
import Foundation

func printUsage() {
    let usage = """
    rotatrix-gestures — emulate a macOS trackpad two-finger pan from a Rotatrix
                        (OpenAxis) trackball.

    USAGE:
      rotatrix-gestures [--config <path>] [--url <ws-url>] [--monitor]

    OPTIONS:
      --config <path>   Load settings from a JSON file (see config.example.json).
      --url <ws-url>    Override the server URL (default ws://127.0.0.1:6607).
      --monitor         Print live axis values instead of emitting gestures.
                        Use this to see which axes respond to ball-roll, then
                        set panXAxis / panYAxis in config.
      -h, --help        Show this help.

    Emitting gestures requires Accessibility permission for the process (or the
    terminal running it): System Settings > Privacy & Security > Accessibility.
    """
    print(usage)
}

// MARK: - Argument parsing

var configPath: String?
var urlOverride: String?
var monitor = false

var args = Array(CommandLine.arguments.dropFirst())
var i = 0
while i < args.count {
    let arg = args[i]
    switch arg {
    case "--config":
        i += 1
        guard i < args.count else { FileHandle.standardError.write(Data("--config needs a path\n".utf8)); exit(2) }
        configPath = args[i]
    case "--url":
        i += 1
        guard i < args.count else { FileHandle.standardError.write(Data("--url needs a value\n".utf8)); exit(2) }
        urlOverride = args[i]
    case "--monitor":
        monitor = true
    case "-h", "--help":
        printUsage(); exit(0)
    default:
        FileHandle.standardError.write(Data("Unknown argument: \(arg)\n".utf8))
        printUsage(); exit(2)
    }
    i += 1
}

// MARK: - Config

var config: Config
do {
    config = try Config.load(path: configPath)
} catch {
    FileHandle.standardError.write(Data("Failed to load config: \(error)\n".utf8))
    exit(1)
}
if let urlOverride { config.url = urlOverride }

func warn(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }

// MARK: - Accessibility check (only needed when actually posting events)

if !monitor && !AXIsProcessTrusted() {
    warn("""
    ⚠️  Accessibility permission is NOT granted for this process. Synthesized
        gestures will be silently ignored by the system until you grant it:
          System Settings > Privacy & Security > Accessibility
        Add the terminal app (or this binary) and re-run. Continuing anyway...
    """)
}

// MARK: - Run

let synth = GestureSynth()
let client = OpenAxisClient(config: config, synth: synth, monitor: monitor)

if monitor {
    warn("Monitor mode: printing axis frames. Roll the ball to see which axes move. Ctrl-C to quit.")
} else {
    warn("Running. Pan: \(config.panXAxis)/\(config.panYAxis). Ctrl-C to quit.")
}

// Clean shutdown on SIGINT / SIGTERM so we don't leave a gesture "stuck" open.
signal(SIGINT, SIG_IGN)
signal(SIGTERM, SIG_IGN)
let sigintSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
let sigtermSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
let onSignal: () -> Void = {
    warn("\nShutting down.")
    client.shutdown()
    exit(0)
}
sigintSource.setEventHandler(handler: onSignal)
sigtermSource.setEventHandler(handler: onSignal)
sigintSource.resume()
sigtermSource.resume()

client.start()
dispatchMain()
