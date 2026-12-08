import Foundation
import Network

/// iOS hides devices on your Wi-Fi from apps until you allow "Local Network" access, and it
/// gives apps no direct way to ask. Advertising + browsing a tiny Bonjour service makes iOS
/// show the prompt, and tells us the answer: the service shows up only once access is allowed.
final class LocalNetworkPermission: NSObject, NetServiceDelegate, @unchecked Sendable {
    enum Answer { case allowed, denied, unknown }

    private var browser: NWBrowser?
    private var service: NetService?
    private var continuation: CheckedContinuation<Answer, Never>?

    /// Shows the prompt if iOS hasn't asked yet. Waits up to `timeout` for the user to answer.
    @MainActor
    static func request(timeout: TimeInterval = 45) async -> Answer {
        let probe = LocalNetworkPermission()
        return await probe.run(timeout: timeout)
    }

    @MainActor
    private func run(timeout: TimeInterval) async -> Answer {
        await withCheckedContinuation { (cont: CheckedContinuation<Answer, Never>) in
            continuation = cont
            let params = NWParameters()
            params.includePeerToPeer = true
            let browser = NWBrowser(for: .bonjour(type: "_hearth._tcp", domain: nil), using: params)
            self.browser = browser
            browser.stateUpdateHandler = { [weak self] state in
                if case .waiting(let error) = state, error.isLocalNetworkDenied {
                    self?.finish(.denied)
                }
            }
            browser.browseResultsChangedHandler = { [weak self] results, _ in
                if !results.isEmpty { self?.finish(.allowed) }
            }
            browser.start(queue: .main)

            let service = NetService(domain: "local.", type: "_hearth._tcp.", name: "Hearth-\(UUID().uuidString.prefix(6))", port: 9)
            service.delegate = self
            self.service = service
            service.publish()

            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                self?.finish(.unknown)
            }
        }
    }

    private func finish(_ answer: Answer) {
        guard let cont = continuation else { return }
        continuation = nil
        browser?.cancel()
        browser = nil
        service?.stop()
        service = nil
        cont.resume(returning: answer)
    }

    func netServiceDidPublish(_ sender: NetService) {
        // Publishing alone isn't proof; wait for the browser to see it (it only can once allowed).
    }

    func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
        if errorDict[NetService.errorCode]?.intValue == -72008 { // NSNetServicesMissingRequiredConfigurationError
            finish(.unknown)
        }
    }
}
