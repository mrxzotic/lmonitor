import Foundation
import SystemConfiguration

extension VPNState {
    static func read() -> Self {
        guard let preferences = SCPreferencesCreate(nil, "lmonitor" as CFString, nil),
              let location = SCNetworkSetCopyCurrent(preferences),
              let services = SCNetworkSetCopyServices(location) as? [SCNetworkService] else {
            return .unknown
        }

        var connected = Set<String>()
        var switching = false
        for service in services where isVPN(service) {
            guard let id = SCNetworkServiceGetServiceID(service),
                  let connection = SCNetworkConnectionCreateWithServiceID(nil, id, nil, nil) else {
                continue
            }
            switch SCNetworkConnectionGetStatus(connection) {
            case .connected:
                connected.insert(id as String)
            case .connecting, .disconnecting:
                switching = true
            default:
                break
            }
        }
        if !connected.isEmpty { return .on(connected) }
        return switching ? .switching : .off
    }

    private static func isVPN(_ service: SCNetworkService) -> Bool {
        let vpnTypes: Set<String> = ["VPN", "IPSec", "L2TP", "PPTP"]
        var interface = SCNetworkServiceGetInterface(service)
        while let layer = interface {
            if let type = SCNetworkInterfaceGetInterfaceType(layer), vpnTypes.contains(type as String) {
                return true
            }
            interface = SCNetworkInterfaceGetInterface(layer)
        }
        return false
    }
}

final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

enum EgressProber {
    private static let chatGPTURL = URL(string: "https://chatgpt.com/cdn-cgi/trace")!
    private static let claudeURL = URL(string: "https://claude.ai/cdn-cgi/trace")!

    static func probe(endpoint: URL, now: Date = Date()) async -> EgressProbeState {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 4
        config.timeoutIntervalForResource = 5
        config.waitsForConnectivity = false

        let delegate = NoRedirectDelegate()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "GET"
        request.setValue("lmonitor/2.0", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .unavailable(L10n.noResponse)
            }
            if http.statusCode == 429 {
                let retrySeconds = parseRetryAfter(http.value(forHTTPHeaderField: "Retry-After")) ?? 60
                return .rateLimited(retryAfter: now.addingTimeInterval(retrySeconds))
            }
            guard http.statusCode == 200 else {
                return .unavailable(L10n.httpCode(http.statusCode))
            }
            guard http.url?.host?.lowercased() == endpoint.host?.lowercased() else {
                return .unavailable(L10n.routeIntercepted)
            }
            guard let trace = String(data: data, encoding: .utf8),
                  let country = Country.fromTrace(trace) else {
                return .unavailable(L10n.unknownResponse)
            }
            return .resolved(country)
        } catch is CancellationError {
            return .idle
        } catch let urlError as URLError where urlError.code == .cancelled {
            return .idle
        } catch let urlError as URLError where urlError.code == .timedOut {
            return .unavailable(L10n.timeout)
        } catch {
            return .unavailable(L10n.noNetwork)
        }
    }

    static func probeChatGPT(now: Date = Date()) async -> EgressProbeState {
        await probe(endpoint: chatGPTURL, now: now)
    }

    static func probeClaude(now: Date = Date()) async -> EgressProbeState {
        await probe(endpoint: claudeURL, now: now)
    }

    static func parseRetryAfter(_ header: String?) -> TimeInterval? {
        guard let raw = header?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if let seconds = TimeInterval(raw), seconds > 0 {
            return min(seconds, 3600)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss z"
        if let date = formatter.date(from: raw) {
            return min(max(date.timeIntervalSinceNow, 15), 3600)
        }
        return nil
    }
}
