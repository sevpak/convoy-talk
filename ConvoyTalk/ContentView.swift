import SwiftUI
import UIKit

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if model.displayName.isEmpty {
                NameSetupView()
            } else {
                MainView()
            }
        }
        // Keep the screen on whenever the app is open.
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onChange(of: scenePhase) { _, phase in
            UIApplication.shared.isIdleTimerDisabled = (phase == .active)
        }
    }
}

// MARK: - First launch

struct NameSetupView: View {
    @EnvironmentObject private var model: AppModel
    @State private var name = ""

    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.system(size: 64))
                .foregroundStyle(.green)
            Text("Convoy Talk")
                .font(.largeTitle.bold())
            Text("What should the group call you?")
                .foregroundStyle(.secondary)
            TextField("Your name", text: $name)
                .textFieldStyle(.roundedBorder)
                .font(.title2)
                .submitLabel(.done)
                .onSubmit(save)
                .padding(.horizontal, 40)
            Button("Continue", action: save)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(trimmed.isEmpty)
            Spacer()
        }
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func save() {
        guard !trimmed.isEmpty else { return }
        model.displayName = String(trimmed.prefix(24))
    }
}

// MARK: - Main screen

struct MainView: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage("tapToToggle") private var tapToToggle = false
    @State private var showingSettings = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                groupBar
                FriendsList()
                Spacer(minLength: 0)
                talkerLabel
                TalkButton(tapToToggle: tapToToggle)
                    .padding(.bottom, 24)
            }
            .padding(.horizontal)
            .navigationTitle("Convoy Talk")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                }
            }
            .sheet(isPresented: $showingSettings) {
                SettingsView()
            }
            .overlay(alignment: .top) { messageBanner }
        }
    }

    private var groupBar: some View {
        HStack {
            Circle()
                .fill(model.inGroup ? Color.green : Color.gray)
                .frame(width: 12, height: 12)
            Text(model.inGroup ? "In the group" : (model.joining ? "Joining…" : "Not in the group"))
                .font(.headline)
            Spacer()
            if model.inGroup {
                Button("Leave", role: .destructive) { model.leave() }
                    .buttonStyle(.bordered)
            } else {
                Button("Join group") { model.join() }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.joining)
            }
        }
        .padding(.top, 8)
    }

    private var talkerLabel: some View {
        let names = model.talkers.map(\.name)
        return Text(model.isTalking ? "You're talking" : (names.isEmpty ? " " : names.joined(separator: ", ") + " talking"))
            .font(.title2.bold())
            .foregroundStyle(model.isTalking ? .red : .orange)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }

    @ViewBuilder
    private var messageBanner: some View {
        if let text = model.message {
            HStack(alignment: .top) {
                Text(text).font(.callout)
                Spacer()
                Button {
                    model.message = nil
                } label: {
                    Image(systemName: "xmark")
                }
            }
            .padding()
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal)
            .task(id: text) {
                try? await Task.sleep(for: .seconds(8))
                if model.message == text { model.message = nil }
            }
        }
    }
}

// MARK: - Talk button

struct TalkButton: View {
    @EnvironmentObject private var model: AppModel
    let tapToToggle: Bool
    @State private var pressing = false

    var body: some View {
        let someoneElse = !model.talkers.isEmpty
        let color: Color = model.isTalking ? .red : (someoneElse ? .orange : .green)
        let label: String
        if !model.inGroup {
            label = "Join to talk"
        } else if model.isTalking {
            label = tapToToggle ? "Tap to stop" : "Talking"
        } else {
            label = tapToToggle ? "Tap to talk" : "Hold to talk"
        }

        return Circle()
            .fill(color.gradient)
            .frame(width: 240, height: 240)
            .overlay(
                VStack(spacing: 8) {
                    Image(systemName: model.isTalking ? "mic.fill" : "mic")
                        .font(.system(size: 48, weight: .bold))
                    Text(label).font(.title2.bold())
                }
                .foregroundStyle(.white)
            )
            .scaleEffect(model.isTalking ? 1.05 : 1)
            .animation(.easeOut(duration: 0.15), value: model.isTalking)
            .opacity(model.inGroup ? 1 : 0.35)
            .sensoryFeedback(.impact(weight: .heavy), trigger: model.isTalking)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard model.inGroup, !pressing else { return }
                        pressing = true
                        if !tapToToggle { model.startTalking() }
                    }
                    .onEnded { _ in
                        pressing = false
                        guard model.inGroup else { return }
                        if tapToToggle {
                            model.isTalking ? model.stopTalking() : model.startTalking()
                        } else {
                            model.stopTalking()
                        }
                    }
            )
            .accessibilityLabel(label)
    }
}

// MARK: - Friends list

struct FriendsList: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let friends = model.sortedFriends
        if friends.isEmpty {
            VStack(spacing: 8) {
                Text("No one yet")
                    .font(.headline)
                Text("Friends show up here when their phones are nearby with Convoy Talk open. Wi-Fi and Bluetooth need to be on; no signal is needed.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.vertical, 24)
        } else {
            List(friends) { friend in
                FriendRow(friend: friend)
            }
            .listStyle(.plain)
        }
    }
}

struct FriendRow: View {
    @EnvironmentObject private var model: AppModel
    let friend: Friend

    var body: some View {
        let status = model.status(of: friend)
        HStack {
            Circle()
                .fill(color(for: status))
                .frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(friend.name.isEmpty ? "Unknown" : friend.name)
                    .font(.headline)
                Text(text(for: status))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if model.canRing(friend) {
                Button {
                    model.ringFriend(friend)
                } label: {
                    Label("Ring", systemImage: "bell.and.waves.left.and.right")
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
            }
        }
        .padding(.vertical, 4)
    }

    private func color(for status: FriendStatus) -> Color {
        switch status {
        case .talking: return .orange
        case .connected: return .green
        case .nearbyNotListening: return .yellow
        case .dropped: return .red
        case .left, .notSeen: return .gray
        }
    }

    private func text(for status: FriendStatus) -> String {
        switch status {
        case .talking: return "Talking"
        case .connected: return "Connected"
        case .nearbyNotListening: return "Nearby, but not in the group. Ring them."
        case let .left(date): return "Left \(ago(date))"
        case let .dropped(date): return "Dropped out \(ago(date))"
        case .notSeen: return "Not seen yet"
        }
    }

    private func ago(_ date: Date) -> String {
        let seconds = Int(model.now.timeIntervalSince(date))
        if seconds < 60 { return "just now" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes) min ago" }
        return "\(minutes / 60) hr ago"
    }
}

// MARK: - Settings

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("tapToToggle") private var tapToToggle = false
    @State private var name = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Your name") {
                    TextField("Name", text: $name)
                }
                Section {
                    Toggle("Tap to talk, tap to stop", isOn: $tapToToggle)
                } footer: {
                    Text("Off: hold the button while you talk. On: tap once to start and again to stop.")
                }
                Section("In the truck") {
                    Text("With CarPlay or truck Bluetooth, the group plays like a hands-free call. The call's Mute button is a talk switch: unmute to talk, mute to stop.")
                    Text("To open Convoy Talk automatically, make a Shortcuts automation: When CarPlay connects → Open App → Convoy Talk.")
                }
                Section("If someone drops out") {
                    Text("Their name turns red. If their phone is nearby but the app is frozen or locked, a Ring button appears and rings their phone like a call. Nothing can reach a phone that's off, has Bluetooth off, or where the app was swiped closed.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { model.displayName = String(trimmed.prefix(24)) }
                        dismiss()
                    }
                }
            }
            .onAppear { name = model.displayName }
        }
    }
}
