<p align="center"><img src="website/chrome.webp" alt="" width="130"></p>

# Tether

**Control your Mac from your iPhone, or talk to it from your desk.** Tether pairs a native Mac menu bar app with an iPhone companion. The Mac runs the work. You can watch it, answer a question, take over the pointer or bring a file back to your phone.

[See the interactive story](https://tether.twiss.app/) · [Get started](https://tether.twiss.app/setup) · [User guide](docs/user-guide.md) · [Developer guide](docs/developer-guide.md) · [MIT license](LICENSE)

**[Download Tether for Mac](https://github.com/twiss-io/tether/releases/latest/download/Tether.dmg)** (Apple silicon, macOS 26 or newer). The Mac app is signed and notarized. The iPhone companion is not on the App Store yet, so you build it from source. The project does not include a hosted relay or any AI credentials. The web demos use sample data. They never connect to your desktop.

## A day with Tether

You’re on the train and a presentation starts in ten minutes. Your paired Mac is awake at home and you’ve configured remote access. Ask it to open the presentation. In **Screen**, check the slide on your iPhone, switch to control and advance the deck. In **Files**, save the PDF you placed in your shared folder. Once it’s saved locally, the PDF travels with you even when the connection drops.

At your desk, **Control–Option–T** starts voice input. Try “Open Notes” before configuring an AI provider.

| What you want to do | Where to start | What to expect |
| --- | --- | --- |
| Ask or dictate | Home on iPhone, Chats on Mac | Text, hold-to-talk, hands-free, optional spoken replies and a visible request queue |
| See the desktop | Screen | Pick a display, pinch to zoom, enable Touch or Trackpad control and type |
| Transfer a file | Files | Browse a folder approved for this phone and save files up to 32 MB. New uploads require a separate switch |
| Move a link | Files → Clipboard | One-time copy of plain text up to 64 KB in either direction |
| Follow a coding job | Agents | Claude Code or Codex in an approved project folder, with progress and cancellation |
| Repeat a task | Routines and Automations | Named or scheduled requests, event triggers and optional phone management |
| Continue a chat | Settings → Phones & Folders | Opt-in sync of recent chat text. Screenshots and coding logs stay on their original device |
| Pause access | Mac menu → Enter Private Mode | Stops new remote work and pauses listening and automations. Check in-flight work separately |

## What you need

| Component | Requirements |
| --- | --- |
| Mac | Apple silicon and macOS 26 or newer. To build from source, Xcode 26 or newer with its command-line tools selected |
| iPhone companion | iOS 26 or newer, [XcodeGen](https://github.com/yonaskolb/XcodeGen), a signing team and distinct app and widget identifiers |
| Local pairing | Both devices on a network that allows direct connections |
| Optional AI | A supported assistant configured in Settings → Brain. Coding jobs need the corresponding local CLI and its own sign-in |
| Optional relay | Node 24 for development, a Cloudflare account for deployment and a relay password you choose |

## Run your first request

### 1. Install the Mac app

[Download Tether.dmg](https://github.com/twiss-io/tether/releases/latest/download/Tether.dmg), open it and drag Tether to Applications. From version 1.0.1, Tether tells you about new versions and can install them. If you have 1.0.0, download the newer version once.

Or build it from source:

```sh
git clone https://github.com/twiss-io/tether.git
cd tether
scripts/build-helper.sh
build/Tether.app/Contents/MacOS/TetherHelper --check
open build/Tether.app
```

The build script looks for a local Apple Development identity and can fall back to ad hoc signing. The check launches the executable in isolation, checks bundled files and renders the Orbit mark offscreen. It does not make a live connection.

Keep one copy at a stable location. To install your own build under Applications, quit Tether and move the built app there before granting permissions. Use the menu bar icon to reopen the window. Click **Continue to Tether** if you want to postpone optional permissions.

Type **Open Notes** in Chats. If Notes opens, try voice. Simple commands work locally. Tasks that need a model depend on your assistant, network and provider plan.

### 2. Build the phone app

```sh
# From the repository root. Install XcodeGen first if needed.
brew install xcodegen
(cd iOS && xcodegen generate)
open iOS/Tether.xcodeproj
```

Select your team for **Tether** and **TetherWidgets** in Signing & Capabilities. Use a unique application ID such as `com.example.yourname.tether` and give the widget that ID plus `.widgets`. Select the **Tether** scheme and your unlocked phone, then Run. Save identifier changes in your local `iOS/project.yml` if you regenerate the project. Keep private signing material outside Git.

### 3. Pair and verify

1. In the Mac menu, choose **Pair a Phone**. Leave the window open.
2. On your iPhone, allow Local Network and scan the QR code from inside Tether. Compare the codes and approve on the Mac only if they match.
3. Send “Open Calendar” from Home. For a live view, enable Screen Recording for Tether on the Mac, reopen it and select **Screen** on the phone.
4. In Mac **Settings → Phones & Folders**, enable only the capabilities you need per phone. Test with an empty folder and a disposable text file first.

See the [user guide](docs/user-guide.md) for the full permission map, device switching, file transfers and troubleshooting.

## Trust and privacy

- Only pair a phone you control. A paired phone can request real actions on your Mac. Direct screen control can interact with apps outside the shared folder.
- New installations start with **Ask Before Acting** enabled. Existing settings are preserved. Keep **Ask Before Risky Actions** on. Approval checks cover supported actions and cannot guarantee that every effect of an app, web page or agent will be recognized.
- The iPhone transcribes voice on device. The Mac may send text, selected content, screenshots or code to an assistant you configure. Review provider terms, usage and cost before using sensitive data.
- Pairing establishes device identities. Traffic between paired devices is encrypted, including through the optional relay. The relay sees connection metadata. Live viewing streams video. Separate task screenshots may remain in history.
- Local chat history and exported files may contain private information. Review [the security policy](SECURITY.md) before testing with real projects.

## Explore further

- [Hands-free reference](docs/hands-free-guide.md) covers wake phrases, follow-ups, quick actions and speech limits.
- [Developer guide](docs/developer-guide.md) covers architecture, test commands, bundled helpers, release checks and website deployment.
- [Self-hosted relay](relay/README.md) explains away-from-home connectivity.
- [Task notifications](docs/job-push.md) explains local alerts and optional developer APNs.
- [Contributing](CONTRIBUTING.md) explains how to test and submit changes.

## License

Tether is available under the [MIT license](LICENSE). The bundled website renderer uses [Three.js under its own MIT license](website/vendor/three-LICENSE.txt). Third-party assistants, developer tools and cloud services are separate products.
