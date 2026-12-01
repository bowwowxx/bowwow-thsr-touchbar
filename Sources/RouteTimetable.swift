import Foundation

struct TrainPosition {
    let number: String
    let direction: Direction
    // Fractional station index in the station list. The map spaces stations evenly.
    let position: Double
}

struct RouteTimetable {
    private struct Document: Decodable {
        let schema: Int
        let date: String
        let routes: [String: Route]
    }

    private struct Route: Decodable {
        let direction: Direction
        let origin: String
        let destination: String
        let stops: [Stop]
    }

    private struct Stop: Decodable {
        let station: String
        let arrival: String
        let departure: String

        init(from decoder: Decoder) throws {
            var fields = try decoder.unkeyedContainer()
            station = try fields.decode(String.self)
            arrival = try fields.decode(String.self)
            departure = try fields.decode(String.self)
            guard fields.isAtEnd else { throw TimetableError.route }
        }
    }

    private struct Call {
        let station: Int
        let arrival: Date
        let departure: Date
    }

    private struct Trip {
        let number: String
        let direction: Direction
        let calls: [Call]

        func position(at now: Date) -> TrainPosition? {
            guard let first = calls.first, let last = calls.last,
                  now >= first.departure, now < last.arrival else { return nil }
            for (previous, next) in zip(calls, calls.dropFirst()) {
                if now <= previous.departure {
                    return TrainPosition(number: number, direction: direction, position: Double(previous.station))
                }
                if now < next.arrival {
                    let duration = next.arrival.timeIntervalSince(previous.departure)
                    let progress = now.timeIntervalSince(previous.departure) / duration
                    let position = Double(previous.station) + progress * Double(next.station - previous.station)
                    return TrainPosition(number: number, direction: direction, position: position)
                }
            }
            return nil
        }
    }

    let day: String
    let bytes: Data
    private let start: Date
    private let lastArrival: Date
    private let trips: [Trip]

    init(_ bytes: Data, now: Date, allowOlder: Bool = false) throws {
        guard bytes.count <= Timetable.limit else { throw TimetableError.size }
        let document: Document
        do { document = try JSONDecoder().decode(Document.self, from: bytes) }
        catch { throw TimetableError.invalidJSON }
        guard document.schema == 1, let start = TaipeiTime.start(of: document.date) else { throw TimetableError.invalidJSON }
        guard !document.routes.isEmpty else { throw TimetableError.empty }
        let today = TaipeiTime.day(now)
        guard document.date == today || (allowOlder && document.date < today) else {
            throw TimetableError.wrongDay(document.date)
        }
        let trips = try document.routes.sorted(by: { $0.key < $1.key }).map { number, route in
            try Self.trip(number, route: route, start: start)
        }

        self.day = document.date
        self.bytes = bytes
        self.start = start
        self.trips = trips
        lastArrival = trips.compactMap { $0.calls.last?.arrival }.max() ?? start
    }

    func positions(at now: Date) -> [TrainPosition] {
        guard now >= start else { return [] }
        // A trip from the previous service day can still be en route just after midnight.
        let reference = TaipeiTime.day(now) == day || now < lastArrival
            ? now : TaipeiTime.referenceTime(now, on: start)
        return trips.compactMap { $0.position(at: reference) }
    }

    private static func trip(_ number: String, route: Route, start: Date) throws -> Trip {
        guard !number.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              route.stops.count >= 2,
              route.stops.first?.station == route.origin, route.stops.last?.station == route.destination
        else { throw TimetableError.route }
        var previousMinute: Int?
        var dayOffset = 0
        func time(_ value: String) throws -> Date {
            guard let time = TaipeiTime.time(value) else { throw TimetableError.time }
            let minute = time.hour * 60 + time.minute
            if let previousMinute, minute < previousMinute { dayOffset += 1 }
            guard dayOffset <= 1 else { throw TimetableError.route }
            previousMinute = minute
            return start.addingTimeInterval(TimeInterval((dayOffset * 1440 + minute) * 60))
        }

        var calls: [Call] = []
        for stop in route.stops {
            guard let index = Station.indices[stop.station] else { throw TimetableError.route }
            let arrival = try time(stop.arrival)
            let departure = try time(stop.departure)
            if let previous = calls.last {
                let ordered = route.direction == .south ? previous.station < index : previous.station > index
                guard ordered, previous.departure < arrival else { throw TimetableError.route }
            }
            calls.append(Call(station: index, arrival: arrival, departure: departure))
        }
        return Trip(number: number, direction: route.direction, calls: calls)
    }
}
