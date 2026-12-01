import Foundation

struct RailwaySimulation {
    enum Heading: Equatable {
        case right, left

        var sign: Double { self == .right ? 1 : -1 }
        var reversed: Self { self == .right ? .left : .right }
    }

    enum Speed: Int, CaseIterable {
        case slow, normal, fast

        var multiplier: Double {
            switch self {
            case .slow: return 0.5
            case .normal: return 1
            case .fast: return 2
            }
        }

        var label: String {
            switch self {
            case .slow: return "0.5×"
            case .normal: return "1×"
            case .fast: return "2×"
            }
        }
    }

    enum Phase: Equatable {
        case running
        case atStation(remaining: TimeInterval)
        case inTunnel(remaining: TimeInterval)
    }

    static let station = 0.53
    static let dwellDuration: TimeInterval = 2.8
    static let tunnelDuration: TimeInterval = 0.8
    private static let edge = 0.16
    private static let baseRate = 0.19

    private(set) var position = 0.17
    private(set) var heading = Heading.right
    private(set) var speed = Speed.normal
    private(set) var phase = Phase.running
    private(set) var stopRequested = false

    var boardingProgress: Double? {
        guard case .atStation(let remaining) = phase else { return nil }
        return 1 - remaining / Self.dwellDuration
    }

    @discardableResult
    mutating func requestStop() -> Bool {
        guard !stopRequested, boardingProgress == nil else { return false }
        stopRequested = true
        return true
    }

    @discardableResult
    mutating func changeSpeed(by step: Int) -> Bool {
        let next = speed.rawValue + min(1, max(-1, step))
        guard let speed = Speed(rawValue: next), speed != self.speed else { return false }
        self.speed = speed
        return true
    }

    mutating func advance(by elapsed: TimeInterval) {
        guard elapsed.isFinite, elapsed > 0 else { return }
        var time = min(elapsed, 60)
        while time > 0 {
            switch phase {
            case .running:
                let stationAhead = (Self.station - position) * heading.sign > 0
                let stopsHere = stopRequested && stationAhead
                let end = heading == .right ? 1 + Self.edge : -Self.edge
                let target = stopsHere ? Self.station : end
                let rate = Self.baseRate * speed.multiplier
                let arrival = abs(target - position) / rate
                if time < arrival {
                    position += heading.sign * rate * time
                    return
                }
                position = target
                time -= arrival
                if stopsHere {
                    stopRequested = false
                    phase = .atStation(remaining: Self.dwellDuration)
                } else {
                    phase = .inTunnel(remaining: Self.tunnelDuration)
                }
            case .atStation(let remaining):
                if time < remaining {
                    phase = .atStation(remaining: remaining - time)
                    return
                }
                time -= remaining
                phase = .running
            case .inTunnel(let remaining):
                if time < remaining {
                    phase = .inTunnel(remaining: remaining - time)
                    return
                }
                time -= remaining
                heading = heading.reversed
                phase = .running
            }
        }
    }
}
