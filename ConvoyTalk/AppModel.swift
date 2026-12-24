import AVFoundation
import Combine
import SwiftUI
import UserNotifications

struct Friend: Identifiable, Equatable {
    let id: UUID
    var name: String
    var lastHeard: Date?
    var talking = false
    var leftAt: Date?
    var bluetoothNearby = false
}

enum FriendStatus: Equatable {
    case talking
    case connected
    case nearbyNotListening
    case left(Date)
    case dropped(Date)
    case notSeen
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    /// Seconds without a hello before someone counts as dropped.
    static let dropAfter: TimeInterval = 4

    @Published var displayName: String {
        didSet {
            UserDefaults.standard.set(displayName, forKey: "displayName")
            ring.updateName(displayName)
        }
    }
    @Published private(set) var inGroup = false
    @Published private(set) var joining = false
    @Published private(set) var isTalking = false
    @Published private(set) var friends: [UUID: Friend] = [:]
    @Published var message: String?
    @Published private(set) var now = Date()

    let myID: UUID
    private let network: PeerNetwork
    private let audio: AudioEngine
    private let calls: CallManager
    private let ring: RingBeacon
    private var usingCallKit = false
    private var talkFromCallScreen = false
    private var timer: Timer?

    private init() {
        let defaults = UserDefaults.standard
        let id: UUID
        if let stored = defaults.string(forKey: "peerID"), let parsed = UUID(uuidString: stored) {
            id = parsed
        } else {
            id = UUID()
            defaults.set(id.uuidString, forKey: "peerID")
        }
        let name = defaults.string(forKey: "displayName") ?? ""
        myID = id
        displayName = name
        network = PeerNetwork(myID: id)
        audio = AudioEngine()
        calls = CallManager()
        ring = RingBeacon(myID: id, name: name)

        // Friends from earlier trips show up as "not seen yet".
        let known = defaults.dictionary(forKey: "knownFriends") as? [String: String] ?? [:]
        for (key, friendName) in known {
            if let friendID = UUID(uuidString: key) {
                friends[friendID] = Friend(id: friendID, name: friendName)
            }
        }

        connectComponents()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func connectComponents() {
        let audio = self.audio
        let network = self.network
        let myID = self.myID

        network.onMessage = { [weak self] message in
            if case let .voice(from, _, pcm) = message {
                // Play straight from the network thread for the lowest delay.
                audio.play(from: from, pcm: pcm)
                return
            }
            Task { @MainActor in self?.handle(message) }
        }
        network.onError = { [weak self] text in
            Task { @MainActor in self?.message = text }
        }
        audio.onFrame = { data, seq in
            network.broadcast(.voice(from: myID, seq: seq, pcm: data))
        }
        audio.onError = { [weak self] text in
            Task { @MainActor in self?.message = text }
        }

        calls.onGroupStarted = { [weak self] in self?.groupStarted(viaCallKit: true) }
        calls.onGroupEnded = { [weak self] in self?.groupEnded() }
        calls.onAudioActivated = { [weak self] in self?.startAudio() }
        calls.onAudioDeactivated = { [weak self] in self?.audio.stop() }
        calls.onMuteChanged = { [weak self] muted in
            guard let self else { return }
            if muted {
                self.stopTalking()
            } else {
                self.startTalking(fromCallScreen: true)
            }
        }

        ring.onPeerSeen = { [weak self] id, name in
            guard let self else { return }
            var friend = self.friends[id] ?? Friend(id: id, name: name)
            if !name.isEmpty { friend.name = name }
            friend.bluetoothNearby = true
            self.friends[id] = friend
            self.remember(friend)
        }
        ring.onPeerLost = { [weak self] id in
            self?.friends[id]?.bluetoothNearby = false
        }
        ring.onRung = { [weak self] caller in self?.handleRing(from: caller) }
    }

    // MARK: - Joining and leaving

    func join() {
        guard !inGroup, !joining else { return }
        joining = true
        AVAudioApplication.requestRecordPermission { [weak self] granted in
            Task { @MainActor in
                guard let self else { return }
                guard granted else {
                    self.joining = false
                    self.message = "Convoy Talk needs the microphone. Turn it on in Settings > Convoy Talk."
                    return
                }
                self.calls.startGroupCall { [weak self] error in
                    guard let self else { return }
                    self.joining = false
                    if let error {
                        self.message = "Couldn't start the call screen (\(error.localizedDescription)). Running without it: keep the app open."
                        self.startWithoutCallKit()
                    }
                }
            }
        }
    }

    func leave() {
        guard inGroup else { return }
        if usingCallKit {
            calls.endGroupCall()
        } else {
            groupEnded()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func startWithoutCallKit() {
        do {
            try AudioEngine.configureSession()
            try AVAudioSession.sharedInstance().setActive(true)
            groupStarted(viaCallKit: false)
            startAudio()
        } catch {
            message = "Couldn't start audio: \(error.localizedDescription)"
        }
    }

    private func groupStarted(viaCallKit: Bool) {
        guard !inGroup else { return }
        usingCallKit = viaCallKit
        inGroup = true
        joining = false
        network.start()
        sendHello()
        if viaCallKit {
            // Start muted so the call screen's Mute button works as a talk switch.
            calls.setMuted(true)
        }
    }

    private func startAudio() {
        do {
            try audio.start()
        } catch {
            message = error.localizedDescription
        }
    }

    private func groupEnded() {
        guard inGroup else { return }
        stopTalking()
        network.stop()
        audio.stop()
        inGroup = false
        usingCallKit = false
        for id in friends.keys {
            friends[id]?.talking = false
        }
    }

    // MARK: - Talking

    func startTalking(fromCallScreen: Bool = false) {
        guard inGroup, !isTalking else { return }
        isTalking = true
        talkFromCallScreen = fromCallScreen
        audio.playBeep(.talkStart)
        audio.setTransmitting(true)
        sendHello()
    }

    func stopTalking() {
        guard isTalking else { return }
        isTalking = false
        audio.setTransmitting(false)
        audio.playBeep(.talkEnd)
        sendHello()
        if talkFromCallScreen {
            talkFromCallScreen = false
            calls.setMuted(true)
        }
    }

    var talkers: [Friend] {
        friends.values.filter { status(of: $0) == .talking }.sorted { $0.name < $1.name }
    }

    // MARK: - Friends list

    var sortedFriends: [Friend] {
        friends.values.sorted { lhs, rhs in
            let l = rank(status(of: lhs)), r = rank(status(of: rhs))
            return l == r ? lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending : l < r
        }
    }

    func status(of friend: Friend) -> FriendStatus {
        if let heard = friend.lastHeard, now.timeIntervalSince(heard) < Self.dropAfter, friend.leftAt == nil {
            return friend.talking ? .talking : .connected
        }
        if friend.bluetoothNearby { return .nearbyNotListening }
        if let left = friend.leftAt { return .left(left) }
        if let heard = friend.lastHeard { return .dropped(heard) }
        return .notSeen
    }

    func canRing(_ friend: Friend) -> Bool {
        switch status(of: friend) {
        case .talking, .connected: return false
        default: return friend.bluetoothNearby
        }
    }

    func ringFriend(_ friend: Friend) {
        guard !displayName.isEmpty else { return }
        ring.ring(friend: friend.id, callerName: displayName) { [weak self] sent in
            self?.message = sent
                ? "Ringing \(friend.name)…"
                : "\(friend.name) isn't reachable right now. Their phone may be off, out of range, or the app was swiped closed."
        }
    }

    private func rank(_ status: FriendStatus) -> Int {
        switch status {
        case .talking: return 0
        case .connected: return 1
        case .nearbyNotListening: return 2
        case .dropped: return 3
        case .left: return 4
        case .notSeen: return 5
        }
    }

    private func remember(_ friend: Friend) {
        guard !friend.name.isEmpty else { return }
        let defaults = UserDefaults.standard
        var known = defaults.dictionary(forKey: "knownFriends") as? [String: String] ?? [:]
        if known[friend.id.uuidString] != friend.name {
            known[friend.id.uuidString] = friend.name
            defaults.set(known, forKey: "knownFriends")
        }
    }

    // MARK: - Messages from the group

    private func handle(_ message: WireMessage) {
        switch message {
        case let .hello(from, name, talking):
            guard from != myID else { return }
            var friend = friends[from] ?? Friend(id: from, name: name)
            let wasTalking = friend.talking && friend.lastHeard.map { now.timeIntervalSince($0) < Self.dropAfter } == true
            if !name.isEmpty { friend.name = name }
            friend.lastHeard = Date()
            friend.leftAt = nil
            friend.talking = talking
            friends[from] = friend
            remember(friend)
            if inGroup && talking != wasTalking {
                audio.playBeep(talking ? .someoneStarted : .someoneStopped)
            }
        case let .bye(from):
            friends[from]?.leftAt = Date()
            friends[from]?.talking = false
        case .voice:
            break
        }
    }

    private func handleRing(from caller: String) {
        guard !inGroup else { return }
        calls.reportRing(from: caller) { error in
            guard error != nil else { return }
            // If the call screen can't ring, fall back to a notification.
            let content = UNMutableNotificationContent()
            content.title = "\(caller) is calling the convoy"
            content.body = "Open Convoy Talk to rejoin the group."
            content.sound = .default
            let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request)
        }
    }

    // MARK: - Once a second

    private func sendHello() {
        guard inGroup else { return }
        network.broadcast(.hello(from: myID, name: displayName, talking: isTalking))
    }

    private func tick() {
        now = Date()
        sendHello()
        audio.flushStale()
    }
}
