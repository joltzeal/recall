import Foundation
import RecallContracts

struct ProximityCalibration {
    enum Step: Equatable {
        case desk(Int), walk(Int), away(Int), insufficient, overlap, finished(Int)
    }

    let start: TimeInterval
    private var desk = [Int]()
    private var away = [Int]()

    init(start: TimeInterval) {
        self.start = start
    }

    mutating func sample(_ signal: Int?, at now: TimeInterval) -> Step {
        let elapsed = Int(now - start)
        if elapsed < 20 {
            if let signal { desk.append(signal) }
            return .desk(20 - elapsed)
        }
        if elapsed < 30 { return .walk(30 - elapsed) }
        if elapsed < 50 {
            if let signal { away.append(signal) }
            return .away(50 - elapsed)
        }
        guard desk.count >= 12, away.count >= 12 else { return .insufficient }
        let weakDesk = desk.sorted()[(desk.count - 1) / 10]
        let strongAway = away.sorted()[away.count - 1 - (away.count - 1) / 10]
        guard weakDesk - strongAway >= 12 else { return .overlap }
        return .finished((weakDesk + strongAway) / 2)
    }
}

/// One observation per second. A missing reading is distinct from a weak one.
/// Reset the detector at session boundaries, on radio faults and after each lock.
struct ProximityDetector {
    enum Decision: Equatable {
        case waiting, near, leaving(Int), missing(Int?), departed
    }

    private var recent = [Int]()
    private var lastSeen: TimeInterval?
    private var weakSince: TimeInterval?
    private var consecutiveNear = 0
    private var armed = false

    mutating func sample(_ signal: Int?, at now: TimeInterval, settings: ProximitySettings) -> Decision {
        guard let binding = settings.binding else { return .waiting }
        guard let signal else {
            recent.removeAll(keepingCapacity: true)
            consecutiveNear = 0
            weakSince = nil
            guard armed, let lastSeen else { return .waiting }
            guard settings.timeout > 0 else { return .missing(nil) }
            let remaining = settings.timeout - Int(now - lastSeen)
            return remaining > 0 ? .missing(remaining) : .departed
        }

        lastSeen = now
        recent.append(signal)
        if recent.count > 5 { recent.removeFirst() }
        if !armed {
            consecutiveNear = signal >= binding.arrival ? consecutiveNear + 1 : 0
            guard consecutiveNear >= 3 else { return .waiting }
            armed = true
            return .near
        }

        let median = recent.sorted()[recent.count / 2]
        // The stronger arrival threshold is only needed to establish presence.
        // A recovered signal must not leave an expired departure timer armed.
        guard median <= binding.departure else {
            weakSince = nil
            return .near
        }
        let start = weakSince ?? now
        weakSince = start
        let remaining = settings.delay - Int(now - start)
        return remaining > 0 ? .leaving(remaining) : .departed
    }
}
