import Foundation

protocol SyncRequest: AnyObject { func cancel() }

enum Download: Equatable {
    case station(Station)
    case routes

    func path(day: String) -> String {
        switch self {
        case .station(let station): return "timetable/\(day)-station-\(station.id).json"
        case .routes: return "routes/\(day).json"
        }
    }
}

protocol TimetableHTTP {
    func fetch(day: String, download: Download, completion: @escaping (Result<Data, Error>) -> Void) -> SyncRequest
}

enum HTTPError: LocalizedError {
    case response, redirect, html, status(Int, String?)

    var errorDescription: String? {
        switch self {
        case .response: return "GitHub 回應無效"
        case .redirect: return "GitHub 回應包含未允許的重新導向"
        case .html: return "GitHub 回傳網頁，預期為 JSON"
        case .status(404, _): return "GitHub 尚無今日資料（HTTP 404）"
        case .status(let status, _): return "GitHub 同步失敗（HTTP \(status)）"
        }
    }

    func retryDate(now: Date) -> Date? {
        guard case .status(_, let header?) = self else { return nil }
        let value = header.trimmingCharacters(in: .whitespacesAndNewlines)
        if let seconds = Int(value), seconds >= 0 {
            return now.addingTimeInterval(TimeInterval(seconds))
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss zzz"
        return formatter.date(from: value)
    }
}

struct GitHubTimetableHTTP: TimetableHTTP {
    var protocolClasses: [AnyClass]? = nil

    static func url(day: String, download: Download) -> URL {
        URL(string: "https://raw.githubusercontent.com/bowwowxx/thsr/main/" + download.path(day: day))!
    }

    func fetch(day: String, download: Download, completion: @escaping (Result<Data, Error>) -> Void) -> SyncRequest {
        let transfer = GitHubTransfer(url: Self.url(day: day, download: download), completion: completion)
        transfer.start(protocolClasses: protocolClasses)
        return transfer
    }
}

// URLSession's serial delegate queue owns the response buffer. Only task.cancel() is called by the store.
private final class GitHubTransfer: NSObject, URLSessionDataDelegate, SyncRequest, @unchecked Sendable {
    private let url: URL
    private let completion: (Result<Data, Error>) -> Void
    private var task: URLSessionDataTask?
    private var bytes = Data()
    private var failure: Error?

    init(url: URL, completion: @escaping (Result<Data, Error>) -> Void) {
        self.url = url
        self.completion = completion
    }

    func start(protocolClasses: [AnyClass]?) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 10
        config.waitsForConnectivity = false
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        if let protocolClasses { config.protocolClasses = protocolClasses }
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        task = session.dataTask(with: request)
        task?.resume()
    }

    func cancel() { task?.cancel() }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        failure = HTTPError.redirect
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        if failure != nil {
            completionHandler(.cancel)
            return
        }
        guard let response = response as? HTTPURLResponse, response.url == url else {
            failure = HTTPError.response
            completionHandler(.cancel)
            return
        }
        if response.statusCode != 200 {
            failure = HTTPError.status(response.statusCode, response.value(forHTTPHeaderField: "Retry-After"))
        } else if response.mimeType?.lowercased() == "text/html" {
            failure = HTTPError.html
        } else if response.expectedContentLength > Timetable.limit {
            failure = TimetableError.size
        }
        completionHandler(failure == nil ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil else { return }
        guard data.count <= Timetable.limit - bytes.count else {
            failure = TimetableError.size
            dataTask.cancel()
            return
        }
        bytes.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        session.finishTasksAndInvalidate()
        if let failure = failure ?? error {
            completion(.failure(failure))
        } else {
            completion(.success(bytes))
        }
    }
}
