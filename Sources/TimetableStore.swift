import CryptoKit
import Darwin
import Foundation
import Network
import os.log

struct BoardState {
    var now: Date
    var day: String
    var station: Station = .taoyuan
    var timetable: Timetable?
    var routes: RouteTimetable?
    var routeWarning: String?
    var syncing = false
    var synced = false
    var lastSuccess: Date?
    var fileWarning: String?
    var operationWarning: String?
    var automaticSync = true

    var usesOldTimetable: Bool { timetable.map { $0.day < day } ?? false }
    var usesOldRoutes: Bool { routes.map { $0.day < day } ?? false }

    var status: String {
        if usesOldTimetable, let timetable { return "舊班表 " + timetable.day.suffix(5).replacingOccurrences(of: "-", with: "/") }
        if syncing { return "同步中" }
        if timetable == nil { return "等待今日班表" }
        return synced ? "已同步" : "本機班表"
    }
    var warning: String? {
        let errors = [fileWarning, operationWarning].compactMap { $0 }
        return errors.isEmpty ? nil : errors.joined(separator: "｜")
    }
}

private struct FileIdentity: Equatable, Codable {
    let device: Int32
    let inode: UInt64
    let size: Int64
    let modifiedSeconds: Int
    let modifiedNanoseconds: Int
    let changedSeconds: Int
    let changedNanoseconds: Int

    init(_ stat: stat) {
        device = stat.st_dev
        inode = stat.st_ino
        size = stat.st_size
        modifiedSeconds = stat.st_mtimespec.tv_sec
        modifiedNanoseconds = stat.st_mtimespec.tv_nsec
        changedSeconds = stat.st_ctimespec.tv_sec
        changedNanoseconds = stat.st_ctimespec.tv_nsec
    }
}

private enum DiskState: Equatable {
    case missing, unreadable, present(FileIdentity)
}

private struct SyncReceipt: Codable {
    let day: String
    let confirmed: Date
    let identity: FileIdentity
    let digest: Data
}

// All mutable store state and file I/O are owned by queue. Observers receive snapshots on the main queue.
final class TimetableStore {
    static let automaticSyncKey = "automaticSync"
    static let stationKey = "selectedStationID"

    private struct Flight {
        let id: UUID
        let generation: UInt64
        var automatic: Bool
        let download: Download
        let request: SyncRequest
    }

    private let queue = DispatchQueue(label: "com.bowwow.thsr.touchbar.timetable", qos: .userInitiated)
    private let clock: () -> Date
    private let http: TimetableHTTP
    private let defaults: UserDefaults
    private let onChange: (BoardState) -> Void
    private let write: (Data, URL) throws -> Void
    private let pollInterval: TimeInterval
    private let periodic: Bool
    private let networkCooldown: TimeInterval
    private let createMonitor: Bool
    let directory: URL
    private var file: URL { directory.appendingPathComponent(state.station.cacheName) }
    private var routeFile: URL { directory.appendingPathComponent("routes.json") }
    private var observedRoutes: DiskState?
    private var state: BoardState
    private var onlineConfirmation = false
    private var receipt: SyncReceipt?
    private var observed: DiskState?
    private var validDisk: FileIdentity?
    private var generation: UInt64 = 0
    private var flight: Flight?
    private var queuedSyncIsAutomatic: Bool?
    private var retryAfter: Date?
    private var ticker: DispatchSourceTimer?
    private var fallback: DispatchSourceTimer?
    private var periodicSync: DispatchSourceTimer?
    private var watcher: DispatchSourceFileSystemObject?
    private var fileDebounce: DispatchWorkItem?
    private var pathDebounce: DispatchWorkItem?
    private var monitor: NWPathMonitor?
    private var hasPathBaseline = false
    private var lastAttemptUptime: TimeInterval?
    private var running = false
    private let log = OSLog(subsystem: "com.bowwow.thsr.touchbar", category: "timetable")
    private var receiptKey: String {
        state.station == .taoyuan ? "timetableSyncReceipt" : "timetableSyncReceipt." + state.station.id
    }

    init(directory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("THSR", isDirectory: true),
         defaults: UserDefaults = .standard, clock: @escaping () -> Date = Date.init,
         http: TimetableHTTP = GitHubTimetableHTTP(),
         write: @escaping (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) },
         pollInterval: TimeInterval = 10, periodic: Bool = true, networkCooldown: TimeInterval = 30,
         monitorNetwork: Bool = true, onChange: @escaping (BoardState) -> Void) {
        self.directory = directory
        self.defaults = defaults
        self.clock = clock
        self.http = http
        self.write = write
        self.pollInterval = pollInterval
        self.periodic = periodic
        self.networkCooldown = networkCooldown
        self.createMonitor = monitorNetwork
        self.onChange = onChange
        let now = clock()
        state = BoardState(now: now, day: TaipeiTime.day(now))
        state.automaticSync = defaults.object(forKey: Self.automaticSyncKey) as? Bool ?? true
        state.station = Station.lookup(defaults.string(forKey: Self.stationKey)) ?? .taoyuan
        restoreReceipt()
    }

    func start() {
        queue.async {
            guard !self.running else { return }
            self.running = true
            self.ensureDirectory()
            self.refresh(forceRead: true)
            self.attachWatcher()
            self.ticker = self.timer(every: 1, leeway: .milliseconds(30)) { [weak self] in
                self?.tick()
            }
            self.fallback = self.timer(every: self.pollInterval, leeway: .milliseconds(150)) { [weak self] in
                self?.checkDirectory()
            }
            self.configureAutomatic()
            self.publish()
            self.sync(automatic: true)
        }
    }

    func stop() {
        queue.sync {
            running = false
            ticker?.cancel()
            fallback?.cancel()
            watcher?.cancel()
            fileDebounce?.cancel()
            ticker = nil
            fallback = nil
            watcher = nil
            stopAutomatic()
            flight?.request.cancel()
            flight = nil
            generation &+= 1
        }
    }

    func synchronize() { queue.async { self.trigger(automatic: false) } }

    func wakeOrClockChange() {
        queue.async {
            guard self.running else { return }
            self.ensureDirectory()
            self.attachWatcher()
            self.trigger(automatic: true, forceRead: true)
        }
    }

    func networkChanged() { queue.async { self.debounceNetworkChange() } }

    func revealDirectory(_ completion: @escaping (URL?) -> Void) {
        queue.async {
            let url: URL? = self.ensureDirectory() ? self.directory : nil
            if url == nil { self.publish() }
            else { self.attachWatcher() }
            DispatchQueue.main.async { completion(url) }
        }
    }

    func setAutomatic(_ enabled: Bool) {
        queue.async {
            guard self.running, enabled != self.state.automaticSync else { return }
            self.state.automaticSync = enabled
            self.defaults.set(enabled, forKey: Self.automaticSyncKey)
            if enabled {
                self.configureAutomatic()
                self.trigger(automatic: true)
            } else {
                self.stopAutomatic()
                if self.queuedSyncIsAutomatic == true { self.queuedSyncIsAutomatic = nil }
                if self.flight?.automatic == true { self.invalidateFlight() }
                self.publish()
            }
        }
    }

    func selectStation(_ station: Station) {
        queue.async {
            guard self.running, station != self.state.station else { return }
            self.invalidateFlight()
            self.queuedSyncIsAutomatic = nil
            self.state.station = station
            self.defaults.set(station.id, forKey: Self.stationKey)
            self.state.timetable = nil
            self.state.fileWarning = nil
            self.state.operationWarning = nil
            self.observed = nil
            self.validDisk = nil
            self.restoreReceipt()
            self.trigger(automatic: true, forceRead: true)
        }
    }

    func importFile(_ url: URL, for station: Station? = nil, completion: @escaping (String?) -> Void) {
        queue.async {
            guard self.running else { return }
            self.refresh()
            var errorMessage: String?
            do {
                let data = try Self.read(url)
                let now = self.clock()
                if try JSONSerialization.jsonObject(with: data) is [String: Any] {
                    let routes = try RouteTimetable(data, now: now)
                    try self.commit(routes)
                } else {
                    guard station == nil || station == self.state.station else { throw TimetableError.station }
                    let timetable = try Timetable(data, now: now, station: self.state.station)
                    try self.commit(timetable)
                    self.setReceipt(nil)
                    self.onlineConfirmation = false
                }
                self.queuedSyncIsAutomatic = nil
                self.invalidateFlight()
                self.state.operationWarning = nil
            } catch {
                let message = "匯入失敗：\(Self.message(for: error))"
                errorMessage = message
                self.state.operationWarning = message
            }
            self.publish()
            DispatchQueue.main.async { completion(errorMessage) }
        }
    }

    private func tick() {
        let changedDay = refreshDate()
        if changedDay {
            reload(force: true)
            reloadRoutes(force: true)
        }
        publish()
        if changedDay { sync(automatic: true) }
    }

    private func trigger(automatic: Bool, forceRead: Bool = false) {
        guard running else { return }
        refresh(forceRead: forceRead)
        publish()
        sync(automatic: automatic)
    }

    private func timer(every seconds: TimeInterval, leeway: DispatchTimeInterval,
                       event: @escaping () -> Void) -> DispatchSourceTimer {
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now() + seconds, repeating: seconds, leeway: leeway)
        source.setEventHandler(handler: event)
        source.resume()
        return source
    }

    private func configureAutomatic() {
        guard state.automaticSync else { return }
        if periodic {
            periodicSync = timer(every: 300, leeway: .seconds(2)) { [weak self] in
                self?.trigger(automatic: true)
            }
        }
        guard createMonitor else { return }
        let monitor = NWPathMonitor()
        hasPathBaseline = false
        monitor.pathUpdateHandler = { [weak self, weak monitor] _ in
            guard let self, let monitor, self.monitor === monitor else { return }
            // The initial path arrives independently of the explicit startup synchronization.
            if self.hasPathBaseline { self.debounceNetworkChange() }
            self.hasPathBaseline = true
        }
        self.monitor = monitor
        monitor.start(queue: queue)
    }

    private func stopAutomatic() {
        periodicSync?.cancel()
        periodicSync = nil
        monitor?.cancel()
        monitor = nil
        pathDebounce?.cancel()
        pathDebounce = nil
    }

    private func debounceNetworkChange() {
        guard running, state.automaticSync else { return }
        pathDebounce?.cancel()
        let elapsed = lastAttemptUptime.map { ProcessInfo.processInfo.systemUptime - $0 } ?? networkCooldown
        let delay = max(1, networkCooldown - elapsed)
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pathDebounce = nil
            // A periodic or manual request may already have covered this path transition.
            if let last = self.lastAttemptUptime,
               ProcessInfo.processInfo.systemUptime - last + 0.05 < self.networkCooldown { return }
            self.trigger(automatic: true)
        }
        pathDebounce = work
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    @discardableResult
    private func ensureDirectory() -> Bool {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            return true
        } catch {
            state.fileWarning = "無法建立或開啟班表資料夾"
            return false
        }
    }

    private func attachWatcher() {
        guard watcher == nil else { return }
        let fd = open(directory.path, O_EVTONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .revoke, .attrib], queue: queue)
        source.setEventHandler { [weak self, weak source] in
            guard let self, let source else { return }
            if !source.data.intersection([.rename, .delete, .revoke]).isEmpty {
                source.cancel()
                self.watcher = nil
            }
            self.fileDebounce?.cancel()
            let work = DispatchWorkItem { [weak self] in
                self?.fileDebounce = nil
                self?.checkDirectory()
            }
            self.fileDebounce = work
            self.queue.asyncAfter(deadline: .now() + .milliseconds(400), execute: work)
        }
        source.setCancelHandler { close(fd) }
        watcher = source
        source.resume()
    }

    private func checkDirectory() {
        guard running else { return }
        if watcher == nil {
            ensureDirectory()
            attachWatcher()
        }
        let changedDay = refreshDate()
        let changed = reload(force: changedDay)
        let routesChanged = reloadRoutes(force: changedDay)
        if changed || routesChanged || changedDay { publish() }
        if changedDay { sync(automatic: true) }
    }

    private func refresh(forceRead: Bool = false) {
        let changedDay = refreshDate()
        reload(force: forceRead || changedDay)
        reloadRoutes(force: forceRead || changedDay)
    }

    @discardableResult
    private func refreshDate() -> Bool {
        let now = clock()
        let day = TaipeiTime.day(now)
        let changed = day != state.day
        state.now = now
        state.day = day
        guard changed else { return false }
        state.operationWarning = nil
        state.routeWarning = nil
        validDisk = nil
        onlineConfirmation = false
        invalidateFlight()
        return true
    }

    @discardableResult
    private func reload(force: Bool) -> Bool {
        let current = Self.identity(at: file)
        guard force || current != observed else { return false }
        let externalChange = observed.map { $0 != current } ?? false
        observed = current
        if externalChange {
            invalidateFlight()
            onlineConfirmation = false
            setReceipt(nil)
        }
        validDisk = nil
        switch current {
        case .missing:
            state.fileWarning = state.fileWarning == "無法建立或開啟班表資料夾" ? state.fileWarning : "找不到 \(state.station.cacheName)"
            setReceipt(nil)
        case .unreadable:
            state.fileWarning = "無法讀取班表檔案"
            setReceipt(nil)
        case .present(let identity):
            do {
                let data = try Self.read(file)
                guard Self.identity(at: file) == current else {
                    observed = nil
                    throw TimetableError.changingFile
                }
                let updated = try Timetable(data, now: state.now, station: state.station, allowOlder: true)
                if state.timetable?.bytes != data {
                    os_log("Loaded valid local station timetable", log: log, type: .default)
                }
                state.timetable = updated
                validDisk = identity
                state.fileWarning = nil
                if let receipt, receipt.day != updated.day || receipt.identity != identity || receipt.digest != Self.digest(data) {
                    onlineConfirmation = false
                    setReceipt(nil)
                }
            } catch {
                setReceipt(nil)
                state.fileWarning = Self.message(for: error)
            }
        }
        return true
    }

    @discardableResult
    private func reloadRoutes(force: Bool, finishingRoutes: Bool = false) -> Bool {
        let current = Self.identity(at: routeFile)
        guard force || current != observedRoutes else { return false }
        let externalChange = observedRoutes.map { $0 != current } ?? false
        observedRoutes = current
        if externalChange, finishingRoutes || flight?.download == .routes {
            invalidateFlight()
        }
        switch current {
        case .missing:
            if state.routes != nil { state.routeWarning = "找不到 routes.json" }
        case .unreadable:
            state.routeWarning = "無法讀取 routes.json"
        case .present:
            do {
                let data = try Self.read(routeFile)
                guard Self.identity(at: routeFile) == current else {
                    observedRoutes = nil
                    throw TimetableError.changingFile
                }
                let routes = try RouteTimetable(data, now: state.now, allowOlder: true)
                if state.routes?.bytes != data { os_log("Loaded valid local route timetable", log: log, type: .default) }
                state.routes = routes
                state.routeWarning = nil
            } catch {
                state.routeWarning = Self.message(for: error)
            }
        }
        return true
    }

    private func invalidateFlight() {
        generation &+= 1
        flight?.request.cancel()
        state.syncing = false
    }

    private func sync(automatic: Bool) {
        guard !automatic || state.automaticSync else { return }
        if let flight {
            if flight.generation == generation {
                if !automatic { self.flight?.automatic = false }
            } else if queuedSyncIsAutomatic != false {
                queuedSyncIsAutomatic = automatic
            }
            return
        }
        if let retryAfter, retryAfter > state.now {
            state.operationWarning = "GitHub 要求稍後重試（\(TaipeiTime.timestamp(retryAfter)) 後）"
            publish()
            return
        }
        state.operationWarning = nil
        begin(.station(state.station), automatic: automatic)
    }

    private func begin(_ download: Download, automatic: Bool) {
        let id = UUID()
        let day = state.day
        let request = http.fetch(day: day, download: download) { [weak self] result in
            guard let self else { return }
            self.queue.async { self.finish(id: id, day: day, result: result) }
        }
        flight = Flight(id: id, generation: generation, automatic: automatic, download: download, request: request)
        lastAttemptUptime = ProcessInfo.processInfo.systemUptime
        state.syncing = true
        publish()
    }

    private func finish(id: UUID, day: String, result: Result<Data, Error>) {
        guard let current = flight, current.id == id else { return }
        flight = nil
        state.syncing = false
        let changedDay = refreshDate()
        reload(force: changedDay)
        reloadRoutes(force: changedDay, finishingRoutes: current.download == .routes)
        if current.generation == generation, day == state.day {
            apply(result, flight: current, day: day)
            if case .station = current.download, current.generation == generation, day == TaipeiTime.day(clock()),
               !current.automatic || state.routes?.day != day || state.routeWarning != nil,
               retryAfter.map({ $0 <= state.now }) ?? true {
                begin(.routes, automatic: current.automatic)
                return
            }
        }
        publish()
        let followUp = queuedSyncIsAutomatic ?? (changedDay ? true : nil)
        queuedSyncIsAutomatic = nil
        if let followUp { sync(automatic: followUp) }
    }

    private func apply(_ result: Result<Data, Error>, flight: Flight, day: String) {
        do {
            let data = try result.get()
            switch flight.download {
            case .station(let station):
                let updated = try Timetable(data, now: state.now, station: station)
                try requireCurrentDay(updated.day)
                reload(force: false)
                guard flight.generation == generation else { return }
                let identity: FileIdentity
                if let validDisk, state.timetable?.bytes == data {
                    identity = validDisk
                } else {
                    identity = try commit(updated)
                }
                setReceipt(SyncReceipt(day: day, confirmed: clock(), identity: identity, digest: Self.digest(data)))
                onlineConfirmation = true
                state.operationWarning = nil
                os_log("Station timetable synchronization completed", log: log, type: .info)
            case .routes:
                let routes = try RouteTimetable(data, now: state.now)
                try requireCurrentDay(routes.day)
                reloadRoutes(force: false, finishingRoutes: true)
                guard flight.generation == generation else { return }
                try commit(routes)
                os_log("Route timetable synchronization completed", log: log, type: .info)
            }
        } catch {
            if let serverDate = (error as? HTTPError)?.retryDate(now: state.now) {
                retryAfter = serverDate
            }
            switch flight.download {
            case .station:
                onlineConfirmation = false
                state.operationWarning = "同步失敗：\(Self.message(for: error))"
            case .routes:
                state.routeWarning = "全線路線同步失敗：\(Self.message(for: error))"
            }
            os_log("Timetable synchronization failed", log: log, type: .info)
        }
    }

    private func requireCurrentDay(_ day: String) throws {
        guard day == TaipeiTime.day(clock()) else { throw TimetableError.wrongDay(day) }
    }

    private func commit(_ routes: RouteTimetable) throws {
        guard ensureDirectory() else { throw CocoaError(.fileWriteNoPermission) }
        try requireCurrentDay(routes.day)
        if state.routes?.bytes != routes.bytes || state.routeWarning != nil || observedRoutes == .missing {
            try write(routes.bytes, routeFile)
        }
        observedRoutes = Self.identity(at: routeFile)
        state.routes = routes
        state.routeWarning = nil
    }

    @discardableResult
    private func commit(_ timetable: Timetable) throws -> FileIdentity {
        guard ensureDirectory() else { throw CocoaError(.fileWriteNoPermission) }
        try requireCurrentDay(timetable.day)
        try write(timetable.bytes, file)
        guard case .present(let identity) = Self.identity(at: file) else { throw CocoaError(.fileReadUnknown) }
        observed = .present(identity)
        validDisk = identity
        state.timetable = timetable
        state.fileWarning = nil
        return identity
    }

    private func setReceipt(_ receipt: SyncReceipt?) {
        if receipt == nil, self.receipt == nil { return }
        self.receipt = receipt
        if let receipt, let encoded = try? PropertyListEncoder().encode(receipt) {
            defaults.set(encoded, forKey: receiptKey)
        } else {
            defaults.removeObject(forKey: receiptKey)
        }
    }

    private func restoreReceipt() {
        receipt = defaults.data(forKey: receiptKey).flatMap { try? PropertyListDecoder().decode(SyncReceipt.self, from: $0) }
        onlineConfirmation = receipt != nil
    }

    private func publish() {
        let now = clock()
        let day = TaipeiTime.day(now)
        var snapshot = state
        snapshot.now = now
        snapshot.day = day
        if let timetable = snapshot.timetable, timetable.day > day { snapshot.timetable = nil }
        if let routes = snapshot.routes, routes.day > day { snapshot.routes = nil }
        snapshot.lastSuccess = snapshot.timetable == nil ? nil : receipt?.confirmed
        snapshot.synced = snapshot.timetable?.day == day && snapshot.automaticSync
            && snapshot.lastSuccess != nil && onlineConfirmation
        let update = onChange
        DispatchQueue.main.async { update(snapshot) }
    }

    private static func digest(_ bytes: Data) -> Data { Data(SHA256.hash(data: bytes)) }

    private static func identity(at url: URL) -> DiskState {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return errno == ENOENT ? .missing : .unreadable }
        guard info.st_mode & S_IFMT == S_IFREG else { return .unreadable }
        return .present(FileIdentity(info))
    }

    private static func read(_ url: URL) throws -> Data {
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw CocoaError(.fileReadUnknown) }
        guard info.st_size <= Timetable.limit else { throw TimetableError.size }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 32 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(handle.fileDescriptor, $0.baseAddress, $0.count) }
            if count == 0 { return result }
            if count < 0 {
                if errno == EINTR { continue }
                throw CocoaError(.fileReadUnknown)
            }
            guard count <= Timetable.limit - result.count else { throw TimetableError.size }
            result.append(contentsOf: buffer.prefix(count))
        }
    }

    private static func message(for error: Error) -> String {
        if let local = error as? LocalizedError, let message = local.errorDescription { return message }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorTimedOut: return "GitHub 連線逾時"
            case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost: return "網路未連線或連線中斷"
            case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: return "無法解析 GitHub 網址"
            case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateUntrusted,
                 NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateHasUnknownRoot,
                 NSURLErrorServerCertificateNotYetValid: return "GitHub TLS 連線或憑證驗證失敗"
            default: return "GitHub 網路請求失敗（\(ns.code)）"
            }
        }
        if ns.domain == NSCocoaErrorDomain, ns.code >= 512 { return "無法寫入班表檔案" }
        return "無法讀取班表檔案"
    }
}
