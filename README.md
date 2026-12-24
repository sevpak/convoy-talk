# Convoy Talk

Offline push-to-talk for iPhones. Phones talk to each other directly over peer-to-peer
Wi-Fi: no Wi-Fi network, cell signal, or extra hardware needed. Built for trucks a few
car lengths apart on the trail.

Version 0.1. It compiles cleanly with Xcode 16 and 26 (checked automatically on every push),
but it hasn't been tried on real phones yet. If something misbehaves, note what happened.

Get it on your Mac:

```
git clone https://github.com/sevpak/convoy-talk.git
open convoy-talk/ConvoyTalk.xcodeproj
```

Later updates: `cd convoy-talk && git pull`, then press Run again in Xcode.

## What it does

- **Join group**: phones nearby with the app open find each other automatically.
- **Hold to talk** (or turn on tap-to-toggle in Settings). Beeps when someone starts and stops.
- **Screen stays on** while the app is open.
- **Keeps working when locked or in another app**: joining starts a "call" on the phone,
  which keeps the app running. In the truck, CarPlay or Bluetooth plays it like a
  hands-free call, and the call's Mute button works as a talk switch (unmute = talk).
- **Who's here list**: green = connected, orange = talking, yellow = phone nearby but not in
  the group, red = dropped out, with how long ago.
- **Ring**: tap Ring on a yellow friend to ring their phone like a call. Works when their app
  is frozen or locked. Can't reach a phone that's off, has Bluetooth off, or where the app
  was swiped closed.

## Build and install (free Apple ID, no paid membership)

One-time setup on your Mac:

1. Install **Xcode** from the Mac App Store (free).
2. Open `ConvoyTalk.xcodeproj` (see the clone command above).
3. Xcode > Settings > Accounts > **+** > Apple ID, and sign in with your normal Apple ID.
4. Click the blue **ConvoyTalk** project at the top left, then the **ConvoyTalk** target >
   **Signing & Capabilities**. Set **Team** to "Your Name (Personal Team)".
   If Xcode says the bundle identifier isn't available, change `win.blon.convoytalk` to
   something unique, like `win.blon.convoytalk.sean`.

For each phone (yours and each friend's):

1. Plug the phone into the Mac with a cable. Unlock it and tap **Trust**.
2. On the phone: Settings > Privacy & Security > **Developer Mode** > On, then restart.
   (The switch shows up after the phone has been plugged into Xcode once.)
3. In Xcode, pick the phone from the device menu at the top, then press **Run** (▶).
4. The first time on each phone: Settings > General > VPN & Device Management > your Apple ID >
   **Trust**. Then open the app.
5. Allow Bluetooth, Local Network, Notifications and Microphone when asked.

## Refresh before a trip

Apps installed with a free Apple ID stop opening **7 days** after they were installed.

- A day or two before you go: plug each phone in, pick it in Xcode, press **Run**.
  That resets the 7 days. Names and the friend list are kept.
- Don't delete the app from the phone; just reinstall over it.
- Free accounts can have up to 3 of your own apps on a phone, and Apple limits how many new
  phones one free account can add per week. If you hit that limit, a friend can do the same
  steps on their own Mac with their own Apple ID, or you can wait a week.

## Testing tips

- **Test background behavior with the app opened from the home screen, not from Xcode.**
  While Xcode's debugger is attached, iOS never freezes the app, so locked-phone tests
  would look better than real life.
- No signal needed, but Wi-Fi and Bluetooth must be on. Airplane Mode is fine if you turn
  Wi-Fi and Bluetooth back on (that's also the easiest way to fake "no signal").
- Auto-open in the truck: Shortcuts app > Automation > **CarPlay** > Connects >
  Open App > Convoy Talk, set to run immediately.

### Test plan

1. **Driveway, 2 phones**: join, talk at 5, 15, 30 and 60 m. Lock one phone, switch to another
   app, put it in a pocket: does audio keep coming? Leave the group on one phone and ring it.
   Swipe the app closed and confirm the other phone shows red.
2. **Parked trucks, engine running**: CarPlay or Bluetooth on, nose to tail. Check echo,
   engine noise and the Mute-button talk switch.
3. **Trail run, about an hour**: note drops, delay, and battery use (keep phones charging).

## How it works

| File | Job |
|---|---|
| `PeerNetwork.swift` | Finds nearby phones (Bonjour) and sends UDP packets over peer-to-peer Wi-Fi |
| `Wire.swift` | Packet format: hello (name, talking), voice, goodbye |
| `AudioEngine.swift` | Mic with echo cancellation, 16 kHz audio in 20 ms packets, playback, beeps |
| `CallManager.swift` | The CallKit "call" that keeps the app alive and drives CarPlay audio |
| `RingBeacon.swift` | Bluetooth link: sees nearby friends and rings them |
| `AppModel.swift` | Ties it together: group state, friends list, talk logic |
| `ContentView.swift` | The screens |

Audio is sent uncompressed (about 256 kbps per talker), which peer-to-peer Wi-Fi handles
easily for a handful of trucks. Compression can come later if range or battery needs it.
