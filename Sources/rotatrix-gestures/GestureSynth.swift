//
//  GestureSynth.swift
//  rotatrix-gestures
//
//  Synthesizes a macOS trackpad two-finger pan via CoreGraphics events:
//
//   * A continuous scroll-wheel event (NSEventTypeScrollWheel, type 22) paired
//     with a gesture-scroll event (NSEventTypeGesture, type 29 / subtype
//     kIOHIDEventTypeScroll) carrying matching phases. This is what a real
//     trackpad emits, so overscroll / rubber-banding / swipe-between-pages all
//     behave naturally.
//
//  The undocumented CGEventField numbers below come from the reverse-engineering
//  lineage CalfTrail Touch -> Mac Mouse Fix.
//
//  All state (phase tracking, sub-pixel accumulation) is only ever touched from
//  the client's serial queue, so no locking is needed here.
//

import CoreGraphics
import Foundation

/// IOHIDEventPhaseBits values reused for both scroll and gesture phase fields.
private enum Phase {
    static let undefined: Int64 = 0
    static let began: Int64 = 1
    static let changed: Int64 = 2
    static let ended: Int64 = 4
}

/// CGMomentumScrollPhase values.
private enum Momentum {
    static let none: Int64 = 0
    static let end: Int64 = 3
}

/// Undocumented / low-level CGEventField numbers (see file header).
private enum Field {
    static let eventType: UInt32 = 55            // same as CGEventSetType
    static let scrollIsContinuous: UInt32 = 88
    static let scrollDeltaAxis1: UInt32 = 11     // vertical, "line" units
    static let scrollDeltaAxis2: UInt32 = 12     // horizontal, "line" units
    static let scrollPointDeltaAxis1: UInt32 = 96
    static let scrollPointDeltaAxis2: UInt32 = 97
    static let scrollFixedPtDeltaAxis1: UInt32 = 93
    static let scrollFixedPtDeltaAxis2: UInt32 = 94
    static let scrollPhase: UInt32 = 99
    static let scrollMomentumPhase: UInt32 = 123
    static let gestureSubtype: UInt32 = 110
    static let gestureScrollX: UInt32 = 116
    static let gestureScrollY: UInt32 = 119
    static let gesturePhase: UInt32 = 132
}

private let kNSEventTypeScrollWheel: Int64 = 22
private let kNSEventTypeGesture: Int64 = 29
private let kIOHIDEventTypeScroll: Int64 = 6

final class GestureSynth {

    // Pan state
    private var panActive = false
    private var panRemX = 0.0   // sub-pixel remainder
    private var panRemY = 0.0

    // MARK: - Pan (two-finger scroll)

    /// Feed a per-frame pan delta in screen pixels. Handles phase transitions
    /// (began on first non-zero motion, changed afterwards) and accumulates
    /// sub-pixel motion so slow rolls still scroll smoothly.
    func pan(dxPixels: Double, dyPixels: Double) {
        panRemX += dxPixels
        panRemY += dyPixels

        let pointX = panRemX.rounded(.towardZero)
        let pointY = panRemY.rounded(.towardZero)

        // Nothing whole to emit yet — keep accumulating.
        if pointX == 0 && pointY == 0 { return }

        panRemX -= pointX
        panRemY -= pointY

        let phase: Int64 = panActive ? Phase.changed : Phase.began
        panActive = true
        postScroll(dx: pointX, dy: pointY, phase: phase, momentum: Momentum.none)
    }

    /// End the current pan gesture, if any.
    func endPan() {
        guard panActive else { return }
        panActive = false
        panRemX = 0
        panRemY = 0
        // Ended event with zero deltas, then a momentum-end to suppress the
        // automatic inertial phase some apps start on their own.
        postScroll(dx: 0, dy: 0, phase: Phase.ended, momentum: Momentum.none)
        postScroll(dx: 0, dy: 0, phase: Phase.undefined, momentum: Momentum.end)
    }

    /// End any in-flight gesture (used on shutdown / active-client change).
    func endAll() {
        endPan()
    }

    private func postScroll(dx: Double, dy: Double, phase: Int64, momentum: Int64) {
        guard let e = CGEvent(source: nil) else { return }
        setInt(e, Field.eventType, kNSEventTypeScrollWheel)
        setInt(e, Field.scrollIsContinuous, 1)

        // Axis1 = vertical (Y), Axis2 = horizontal (X).
        let lineY = (dy / 10.0).rounded(.towardZero)
        let lineX = (dx / 10.0).rounded(.towardZero)
        setInt(e, Field.scrollDeltaAxis1, Int64(lineY))
        setInt(e, Field.scrollPointDeltaAxis1, Int64(dy))
        setInt(e, Field.scrollFixedPtDeltaAxis1, fixedPoint(dy / 10.0))
        setInt(e, Field.scrollDeltaAxis2, Int64(lineX))
        setInt(e, Field.scrollPointDeltaAxis2, Int64(dx))
        setInt(e, Field.scrollFixedPtDeltaAxis2, fixedPoint(dx / 10.0))

        setInt(e, Field.scrollPhase, phase)
        setInt(e, Field.scrollMomentumPhase, momentum)
        e.post(tap: .cgSessionEventTap)

        // The companion gesture-scroll event is only sent during the active
        // touch phase (not for pure momentum-end events).
        if phase != Phase.undefined {
            guard let g = CGEvent(source: nil) else { return }
            setInt(g, Field.eventType, kNSEventTypeGesture)
            setInt(g, Field.gestureSubtype, kIOHIDEventTypeScroll)
            setDouble(g, Field.gestureScrollX, dx == 0 ? -0.0 : dx)
            setDouble(g, Field.gestureScrollY, dy == 0 ? -0.0 : dy)
            setInt(g, Field.gesturePhase, phase)
            g.post(tap: .cgSessionEventTap)
        }
    }

    // MARK: - Field helpers

    private func setInt(_ e: CGEvent, _ field: UInt32, _ value: Int64) {
        e.setIntegerValueField(CGEventField(rawValue: field)!, value: value)
    }

    private func setDouble(_ e: CGEvent, _ field: UInt32, _ value: Double) {
        e.setDoubleValueField(CGEventField(rawValue: field)!, value: value)
    }

    /// 16.16 fixed-point encoding used by the scroll fixed-point delta fields.
    private func fixedPoint(_ value: Double) -> Int64 {
        Int64(value * 65536.0)
    }
}
