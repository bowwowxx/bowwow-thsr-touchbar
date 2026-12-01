import Foundation

enum TaipeiTime {
    static let zone = TimeZone(identifier: "Asia/Taipei")!
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }()

    static func day(_ date: Date) -> String {
        let values = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", values.year ?? 0, values.month ?? 0, values.day ?? 0)
    }

    static func timestamp(_ date: Date) -> String {
        let values = calendar.dateComponents([.hour, .minute], from: date)
        return day(date) + String(format: " %02d:%02d", values.hour ?? 0, values.minute ?? 0)
    }

    static func start(of day: String) -> Date? {
        let parts = day.split(separator: "-", omittingEmptySubsequences: false)
        guard day.utf8.count == 10, parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]), let date = Int(parts[2]),
              let start = calendar.date(from: DateComponents(year: year, month: month, day: date)),
              self.day(start) == day
        else { return nil }
        return start
    }

    static func referenceTime(_ now: Date, on start: Date) -> Date {
        start.addingTimeInterval(now.timeIntervalSince(calendar.startOfDay(for: now)))
    }

    static func time(_ value: String) -> (hour: Int, minute: Int)? {
        let bytes = Array(value.utf8)
        guard bytes.count == 5, bytes[2] == 58,
              [bytes[0], bytes[1], bytes[3], bytes[4]].allSatisfy({ (48...57).contains($0) })
        else { return nil }
        let hour = Int(bytes[0] - 48) * 10 + Int(bytes[1] - 48)
        let minute = Int(bytes[3] - 48) * 10 + Int(bytes[4] - 48)
        guard hour < 24, minute < 60 else { return nil }
        return (hour, minute)
    }
}

struct Station: Hashable {
    let id: String
    let name: String

    var title: String { name + "站" }
    var cacheName: String { self == .taoyuan ? "timetable.json" : "timetable-station-\(id).json" }

    static let taoyuan = Station(id: "1020", name: "桃園")

    // Southbound order from bowwowxx/thsr/stations.json. Available before the first sync.
    static let all: [Station] = [
        Station(id: "0990", name: "南港"), Station(id: "1000", name: "台北"),
        Station(id: "1010", name: "板橋"), .taoyuan,
        Station(id: "1030", name: "新竹"), Station(id: "1035", name: "苗栗"),
        Station(id: "1040", name: "台中"), Station(id: "1043", name: "彰化"),
        Station(id: "1047", name: "雲林"), Station(id: "1050", name: "嘉義"),
        Station(id: "1060", name: "台南"), Station(id: "1070", name: "左營")
    ]
    static let indices = Dictionary(uniqueKeysWithValues: all.enumerated().map { ($0.element.id, $0.offset) })
    static func lookup(_ id: String?) -> Station? {
        guard let id, let index = indices[id] else { return nil }
        return all[index]
    }
}

enum Direction: Int, Codable, CaseIterable {
    case north = 1
    case south = 0

    var title: String { self == .north ? "↑ 北上" : "↓ 南下" }
}

struct Train: Codable {
    struct StationName: Codable {
        let zhTw: String?
        enum CodingKeys: String, CodingKey { case zhTw = "Zh_tw" }
    }

    let day: String
    let stationID: String
    let number: String
    let direction: Direction
    let departure: String
    let arrival: String?
    let destination: StationName?
    let originID: String?
    let destinationID: String?

    enum CodingKeys: String, CodingKey {
        case day = "TrainDate", stationID = "StationID", number = "TrainNo", direction = "Direction"
        case departure = "DepartureTime", arrival = "ArrivalTime", destination = "EndingStationName"
        case originID = "StartingStationID", destinationID = "EndingStationID"
    }
}

enum TimetableError: LocalizedError {
    case size, invalidJSON, empty, mixedDates, station, train, time, duplicate, changingFile, route
    case wrongDay(String)

    var errorDescription: String? {
        switch self {
        case .size: return "班表超過 2 MiB"
        case .invalidJSON: return "JSON 格式或欄位無效"
        case .empty: return "班表沒有任何紀錄"
        case .mixedDates: return "班表包含不同日期"
        case .station: return "班表站碼與所選車站不符"
        case .train: return "班表含有空白車次"
        case .time: return "時刻必須是 00:00 至 23:59 的 HH:mm"
        case .duplicate: return "同一車次的紀錄互相矛盾"
        case .route: return "全線路線的起訖站、停站順序或到發時刻無效"
        case .changingFile: return "班表檔案正在變更，稍後重新讀取"
        case .wrongDay(let day): return "班表日期 \(day) 與今日不符"
        }
    }
}

struct Departure {
    let train: Train
    let date: Date
}

struct Countdown {
    enum Level { case green, yellow, red }
    let seconds: TimeInterval

    var minutes: String { seconds < 60 ? "<1分" : "\(Int(ceil(seconds / 60)))分" }
    var clock: String {
        let rounded = Int(ceil(seconds))
        return String(format: "%02d:%02d", rounded / 60, rounded % 60)
    }
    var level: Level {
        if seconds > 600 { return .green }
        return seconds > 180 ? .yellow : .red
    }
}

struct Timetable {
    static let limit = 2 * 1024 * 1024
    let day: String
    let bytes: Data
    private let byDirection: [Direction: [Departure]]
    private let start: Date

    init(_ bytes: Data, now: Date, station: Station = .taoyuan, allowOlder: Bool = false) throws {
        guard bytes.count <= Self.limit else { throw TimetableError.size }
        let rows: [Train]
        do { rows = try JSONDecoder().decode([Train].self, from: bytes) }
        catch { throw TimetableError.invalidJSON }
        guard let first = rows.first else { throw TimetableError.empty }
        guard rows.allSatisfy({ $0.day == first.day }) else { throw TimetableError.mixedDates }
        let expected = TaipeiTime.day(now)
        guard let start = TaipeiTime.start(of: first.day) else { throw TimetableError.invalidJSON }
        guard first.day == expected || (allowOlder && first.day < expected) else { throw TimetableError.wrongDay(first.day) }

        var byTrain: [String: Int] = [:]
        var departures: [Departure] = []
        var rawRows: [NSDictionary]?
        for (index, row) in rows.enumerated() {
            guard row.stationID == station.id else { throw TimetableError.station }
            guard !row.number.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw TimetableError.train }
            guard let time = TaipeiTime.time(row.departure),
                  row.arrival.map({ TaipeiTime.time($0) != nil }) ?? true,
                  let date = TaipeiTime.calendar.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: start)
            else { throw TimetableError.time }

            if let original = byTrain[row.number] {
                if rawRows == nil { rawRows = try JSONSerialization.jsonObject(with: bytes) as? [NSDictionary] }
                guard let rawRows, rawRows[original].isEqual(rawRows[index]) else { throw TimetableError.duplicate }
                continue
            }
            byTrain[row.number] = index
            // The publisher can include an arrival at the terminus with a populated departure field.
            if row.destinationID != station.id { departures.append(Departure(train: row, date: date)) }
        }

        day = first.day
        self.start = start
        self.bytes = bytes
        byDirection = Dictionary(grouping: departures.sorted {
            $0.date == $1.date ? $0.train.number < $1.train.number : $0.date < $1.date
        }, by: { $0.train.direction })
    }

    func upcoming(_ direction: Direction, now: Date, limit: Int) -> [Departure] {
        let today = TaipeiTime.day(now)
        guard day <= today else { return [] }
        let reference = today == day ? now : TaipeiTime.referenceTime(now, on: start)
        let departures = byDirection[direction] ?? []
        return Array(departures.lazy.filter { $0.date > reference }.prefix(limit))
    }
}
