# Convoy Talk

Offline push-to-talk for iPhones. Phones talk to each other directly over peer-to-peer Wi-Fi, so it works with no Wi-Fi network, no cell signal and no extra hardware. Made for trucks a few car lengths apart on the trail.

<img src="docs/images/main-screen.png" alt="The main screen with three friends and the talk button" width="300">

Version 0.1. It builds cleanly with Xcode 16 and 26 (checked on every push), but it hasn't been tried on real phones yet.

## What it does

- **Join group**: phones nearby with the app open find each other automatically.
- **Hold to talk** (or tap-to-toggle in Settings). Beeps when someone starts and stops.
- **Keeps working when locked or in another app**: joining starts a "call", which keeps the app running. In the truck, CarPlay or Bluetooth plays it like a hands-free call, and the call's Mute button works as a talk switch (unmute = talk).
- **Who's here list**: green = connected, orange = talking, yellow = phone nearby but not in the group, red = dropped out, with how long ago.
- **Ring**: tap Ring on a yellow friend to ring their phone like a call, even when their app is frozen or locked. It can't reach a phone that's off, has Bluetooth off, or where the app was swiped closed.
- **Screen stays on** while the app is open.

## How it works

| File | Job |
|---|---|
| `PeerNetwork.swift` | Finds nearby phones (Bonjour) and sends UDP packets over peer-to-peer Wi-Fi |
| `Wire.swift` | Packet format: hello (name, talking), voice, goodbye |
| `AudioEngine.swift` | Mic with echo cancellation, 16 kHz audio in 20 ms packets, playback, beeps |
| `CallManager.swift` | The CallKit "call" that keeps the app alive and drives CarPlay audio |
| `RingBeacon.swift` | Bluetooth link that sees nearby friends and rings them |
| `AppModel.swift` | Ties it together: group state, friends list, talk logic |
| `ContentView.swift` | The screens |

Audio is sent uncompressed (about 256 kbps per talker), which peer-to-peer Wi-Fi handles easily for a handful of trucks. Compression can come later if range or battery needs it.

### Built with

- Swift, SwiftUI
- Network framework (Bonjour, UDP over peer-to-peer Wi-Fi)
- AVAudioEngine, CallKit, Core Bluetooth

## Running it

### What you need

- A Mac with Xcode 16 or newer
- Two or more iPhones on iOS 17 or newer (one phone runs, but there's nobody to talk to)
- A USB cable
- An Apple ID (a free one works)

### 1. Get the code

```
git clone https://github.com/sevpak/convoy-talk.git
open convoy-talk/ConvoyTalk.xcodeproj
```

### 2. Set up signing

1. Xcode > Settings > Accounts > **+** > Apple ID, and sign in.
2. Click the ConvoyTalk project in the left sidebar, select the ConvoyTalk target, and open **Signing & Capabilities**.
3. Set Team to your Apple ID (it says "Personal Team" for a free account).
4. Change the Bundle Identifier to something unique, like `yourname.convoytalk`. `win.blon.convoytalk` is mine.

### 3. Install on each phone

1. Plug the phone into the Mac, unlock it and tap **Trust**.
2. Turn on Developer Mode: Settings > Privacy & Security > Developer Mode, then restart. If the option isn't there, open Xcode with the phone plugged in first and it shows up.
3. Pick the phone as the run destination in Xcode's toolbar and hit Run.
4. With a free account the first launch gets blocked with "Untrusted Developer". On the phone go to Settings > General > VPN & Device Management, tap your Apple ID and trust it. Then open the app again.
5. Allow Bluetooth, Local Network, Notifications and Microphone when asked.

Apps installed with a free Apple ID stop opening 7 days after they're installed. Plug the phone in and hit Run again a day or two before a trip to reset it. Names and the friend list are kept, so reinstall over the app instead of deleting it.

## Testing tips

- Test locked-phone behavior with the app opened from the home screen, not from Xcode. While the debugger is attached iOS never freezes the app, so it looks better than real life.
- Wi-Fi and Bluetooth have to be on, but no signal is needed. Airplane Mode with Wi-Fi and Bluetooth turned back on is the easiest way to fake "no signal".
- To open it automatically in the truck: Shortcuts > Automation > CarPlay > Connects > Open App > Convoy Talk, set to run immediately.
