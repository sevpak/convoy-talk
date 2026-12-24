import AVFoundation
import CallKit

/// Shows the group as an ongoing phone call. This is what keeps the app
/// running (and the group audible) when the phone is locked or in another app,
/// and what routes audio through CarPlay or truck Bluetooth like a hands-free call.
///
/// The call's Mute button doubles as a talk switch: muted = listening,
/// unmuted = talking. That gives you a talk control on the CarPlay screen.
final class CallManager: NSObject, CXProviderDelegate {
    var onGroupStarted: (() -> Void)?
    var onGroupEnded: (() -> Void)?
    var onAudioActivated: (() -> Void)?
    var onAudioDeactivated: (() -> Void)?
    var onMuteChanged: ((Bool) -> Void)?

    private let provider: CXProvider
    private let controller = CXCallController()
    private(set) var groupCallID: UUID?
    private var ringingCallID: UUID?

    override init() {
        let configuration = CXProviderConfiguration()
        configuration.supportsVideo = false
        configuration.maximumCallGroups = 1
        configuration.maximumCallsPerCallGroup = 1
        configuration.supportedHandleTypes = [.generic]
        configuration.includesCallsInRecents = false
        provider = CXProvider(configuration: configuration)
        super.init()
        provider.setDelegate(self, queue: nil) // main queue
    }

    var isInCall: Bool { groupCallID != nil }

    /// Starts the "call" for the group. Completion runs on the main thread.
    func startGroupCall(completion: @escaping (Error?) -> Void) {
        let id = UUID()
        groupCallID = id
        let action = CXStartCallAction(call: id, handle: CXHandle(type: .generic, value: "Convoy"))
        action.isVideo = false
        controller.request(CXTransaction(action: action)) { [weak self] error in
            DispatchQueue.main.async {
                if error != nil, self?.groupCallID == id { self?.groupCallID = nil }
                completion(error)
            }
        }
    }

    func endGroupCall() {
        guard let id = groupCallID else {
            onGroupEnded?()
            return
        }
        controller.request(CXTransaction(action: CXEndCallAction(call: id))) { [weak self] error in
            guard error != nil else { return }
            DispatchQueue.main.async {
                // The system didn't accept the end request; clean up locally anyway.
                self?.groupCallID = nil
                self?.onGroupEnded?()
            }
        }
    }

    func setMuted(_ muted: Bool) {
        guard let id = groupCallID else { return }
        controller.request(CXTransaction(action: CXSetMutedCallAction(call: id, muted: muted))) { _ in }
    }

    /// Rings this phone like an incoming call because someone in the convoy is trying to reach it.
    func reportRing(from callerName: String, completion: @escaping (Error?) -> Void) {
        guard groupCallID == nil, ringingCallID == nil else {
            completion(nil)
            return
        }
        let id = UUID()
        ringingCallID = id
        let update = CXCallUpdate()
        update.remoteHandle = CXHandle(type: .generic, value: callerName)
        update.localizedCallerName = "\(callerName) · Convoy Talk"
        update.hasVideo = false
        update.supportsHolding = false
        update.supportsGrouping = false
        update.supportsUngrouping = false
        update.supportsDTMF = false
        provider.reportNewIncomingCall(with: id, update: update) { [weak self] error in
            DispatchQueue.main.async {
                if error != nil, self?.ringingCallID == id { self?.ringingCallID = nil }
                completion(error)
            }
        }
        // Stop ringing after 30 seconds if nobody answers.
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
            guard let self, self.ringingCallID == id else { return }
            self.ringingCallID = nil
            self.provider.reportCall(with: id, endedAt: Date(), reason: .unanswered)
        }
    }

    // MARK: - CXProviderDelegate

    func providerDidReset(_ provider: CXProvider) {
        groupCallID = nil
        ringingCallID = nil
        onGroupEnded?()
    }

    func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        try? AudioEngine.configureSession()
        provider.reportOutgoingCall(with: action.callUUID, startedConnectingAt: Date())
        action.fulfill()
        provider.reportOutgoingCall(with: action.callUUID, connectedAt: Date())
        onGroupStarted?()
    }

    func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        try? AudioEngine.configureSession()
        ringingCallID = nil
        groupCallID = action.callUUID
        action.fulfill()
        onGroupStarted?()
    }

    func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        if action.callUUID == ringingCallID {
            // Declined the ring.
            ringingCallID = nil
            action.fulfill()
            return
        }
        groupCallID = nil
        action.fulfill()
        onGroupEnded?()
    }

    func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        action.fulfill()
        onMuteChanged?(action.isMuted)
    }

    func provider(_ provider: CXProvider, perform action: CXSetHeldCallAction) {
        action.fail()
    }

    func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        onAudioActivated?()
    }

    func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        onAudioDeactivated?()
    }
}
