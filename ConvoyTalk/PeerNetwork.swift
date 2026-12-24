import Foundation
import Network

/// Finds nearby phones running Convoy Talk and exchanges packets with them,
/// using Apple's peer-to-peer Wi-Fi (no Wi-Fi network or cell signal needed).
///
/// Every phone advertises a Bonjour service named after its own id and opens
/// one outgoing UDP flow to every other phone it finds. Packets are sent on
/// the outgoing flows and received on the flows the listener accepts.
final class PeerNetwork {
    static let serviceType = "_convoytalk._udp"

    /// Called on the network queue for every packet received.
    var onMessage: (@Sendable (WireMessage) -> Void)?
    /// Called on the network queue when something goes wrong.
    var onError: (@Sendable (String) -> Void)?

    private let myID: UUID
    private let queue = DispatchQueue(label: "convoytalk.network", qos: .userInteractive)
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var outgoing: [String: NWConnection] = [:]
    private var incoming: [ObjectIdentifier: NWConnection] = [:]
    private var endpoints: [String: NWEndpoint] = [:]
    private var running = false

    init(myID: UUID) {
        self.myID = myID
    }

    private var myServiceName: String { myID.uuidString }

    func start() {
        queue.async { self.startOnQueue() }
    }

    /// Sends a goodbye, then shuts everything down.
    func stop() {
        let bye = Wire.encode(.bye(from: myID))
        queue.async {
            guard self.running else { return }
            self.sendOnQueue(bye)
            self.running = false
            // Give the goodbye a moment to leave before closing everything.
            // If the group was rejoined in the meantime, start() already cleaned up.
            self.queue.asyncAfter(deadline: .now() + 0.2) {
                if !self.running { self.closeAll() }
            }
        }
    }

    func broadcast(_ message: WireMessage) {
        let data = Wire.encode(message)
        queue.async { self.sendOnQueue(data) }
    }

    // MARK: - Queue-confined work

    private func makeParameters() -> NWParameters {
        let parameters = NWParameters(dtls: nil, udp: NWProtocolUDP.Options())
        parameters.includePeerToPeer = true
        parameters.serviceClass = .interactiveVoice
        return parameters
    }

    private func startOnQueue() {
        guard !running else { return }
        closeAll()
        running = true
        startListener()
        startBrowser()
    }

    private func startListener() {
        do {
            let listener = try NWListener(using: makeParameters())
            listener.service = NWListener.Service(name: myServiceName, type: Self.serviceType)
            listener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                if case let .failed(error) = state {
                    self.onError?("Couldn't open the group link (\(error)). Retrying.")
                    listener.cancel()
                    self.listener = nil
                    self.queue.asyncAfter(deadline: .now() + 2) {
                        if self.running && self.listener == nil { self.startListener() }
                    }
                }
            }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            onError?("Couldn't open the group link: \(error.localizedDescription)")
        }
    }

    private func startBrowser() {
        let browser = NWBrowser(for: .bonjour(type: Self.serviceType, domain: nil),
                                using: makeParameters())
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            self?.handle(results: results)
        }
        browser.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            if case let .failed(error) = state {
                self.onError?("Couldn't look for nearby phones (\(error)). Retrying.")
                browser.cancel()
                self.browser = nil
                self.queue.asyncAfter(deadline: .now() + 2) {
                    if self.running && self.browser == nil { self.startBrowser() }
                }
            }
        }
        browser.start(queue: queue)
        self.browser = browser
    }

    private func handle(results: Set<NWBrowser.Result>) {
        var visible: [String: NWEndpoint] = [:]
        for result in results {
            if case let .service(name, _, _, _) = result.endpoint, name != myServiceName {
                visible[name] = result.endpoint
            }
        }
        for name in endpoints.keys where visible[name] == nil {
            outgoing[name]?.cancel()
            outgoing[name] = nil
        }
        endpoints = visible
        for (name, endpoint) in visible where outgoing[name] == nil {
            connect(to: endpoint, name: name)
        }
    }

    private func connect(to endpoint: NWEndpoint, name: String) {
        let connection = NWConnection(to: endpoint, using: makeParameters())
        outgoing[name] = connection
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            switch state {
            case .failed, .cancelled:
                guard self.outgoing[name] === connection else { return }
                self.outgoing[name] = nil
                if case .failed = state {
                    connection.cancel()
                    self.queue.asyncAfter(deadline: .now() + 2) { self.retry(name) }
                }
            default:
                break
            }
        }
        connection.start(queue: queue)
        receiveLoop(connection)
    }

    private func retry(_ name: String) {
        guard running, outgoing[name] == nil, let endpoint = endpoints[name] else { return }
        connect(to: endpoint, name: name)
    }

    private func accept(_ connection: NWConnection) {
        let key = ObjectIdentifier(connection)
        incoming[key] = connection
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.incoming[key] = nil
            default:
                break
            }
        }
        connection.start(queue: queue)
        receiveLoop(connection)
    }

    private func receiveLoop(_ connection: NWConnection) {
        connection.receiveMessage { [weak self, weak connection] data, _, _, error in
            guard let self, let connection else { return }
            if let data, !data.isEmpty, let message = Wire.decode(data) {
                self.onMessage?(message)
            }
            if error == nil, self.running {
                self.receiveLoop(connection)
            }
        }
    }

    private func sendOnQueue(_ data: Data) {
        for connection in outgoing.values {
            if case .ready = connection.state {
                connection.send(content: data, completion: .idempotent)
            }
        }
    }

    private func closeAll() {
        listener?.cancel()
        listener = nil
        browser?.cancel()
        browser = nil
        outgoing.values.forEach { $0.cancel() }
        incoming.values.forEach { $0.cancel() }
        outgoing.removeAll()
        incoming.removeAll()
        endpoints.removeAll()
    }
}
