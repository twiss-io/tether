# Developing Tether

[README](../README.md) · [User guide](user-guide.md) · [Security policy](../SECURITY.md) · [Contribution guide](../CONTRIBUTING.md)

Tether is a Swift package, a generated iOS project, an optional Cloudflare relay and a separate static website. You can work on the Mac app without a phone, model provider or cloud account. Start with a local request, add the companion, then enable optional services one at a time.

## Environment

- Use a Mac with macOS 26 or later, Xcode 26 or later and the macOS and iPhoneOS SDKs. The package uses Swift tools 6.0. The iPhone project uses the Swift 5 language mode.
- Install XcodeGen for iOS. Pick your team in Xcode for a physical phone. CI builds a generic iOS target without a signing identity.
- Use Node 24 and npm for relay tests and website tools. The lockfile in `relay/` pins Wrangler. Web assets are included so a visitor does not need a package manager or third-party CDN.
- No personal API key, pairing secret, AI subscription or developer certificate is required to run the local Swift tests.

```sh
git clone https://github.com/twiss-io/tether.git
cd tether
xcodebuild -version
xcrun --sdk macosx --show-sdk-version
xcrun --sdk iphoneos --show-sdk-version
swift --version
node --version
npm ci --prefix relay
```

If the command-line tools point to another Xcode, set `DEVELOPER_DIR` for the current shell. Keep private signing overrides and relay configuration outside the checkout.

## Code map

| Path | Responsibility |
| --- | --- |
| `Package.swift` | SwiftPM targets, dependencies and platform minimums |
| `Sources/RemoteCore` | Wire messages, pairing payloads, shared models and protocol limits |
| `Sources/RemoteTransport` | WebSocket connections, discovery, session setup and relay transport |
| `Sources/RemoteClient` | ClientSession, per-Mac state, conversations, input mapping, video receiver, voice and shared Orbit views |
| `Sources/HelperCore` | HelperServer, pairing and device storage, RequestCoordinator, permissions, file exchange, agent backends, automation and task alerts |
| `Sources/MacTools` and `Sources/ToolKit` | Local commands, Mac operations, tool definitions and policies |
| `Sources/TetherHelper` | AppKit lifecycle, menus, SwiftUI windows, onboarding, voice, automation UI and pairing |
| `Sources/RemoteHook`, `TetherTools`, `TetherBrain` and `TetherChrome` | Bundled processes for approval hooks, tools, model integration and the Chrome bridge |
| `chrome-extension/` | Optional Manifest V3 extension and native messaging client |
| `iOS/Tether` | SwiftUI app, AppModel, services, views and shared surfaces |
| `iOS/TetherWidgets` | Widget and Live Activity extension. Shared status excludes chat text |
| `Sources/FakeHelper` and `iOS/TetherUITests` | Scripted helper, interface tests and explicitly opt-in real desktop demo |
| `relay/` | Optional Worker and Durable Object for away-from-home transport |
| `website/` | Independent product site, local simulation and Three.js artwork |

## Request lifecycle

1. On first use the Mac displays a short-lived pairing link. A direct local connection proves the intended Mac identity. A valid code and Mac-side approval add a phone to the paired store. Refreshing or closing the window invalidates the earlier attempt.
2. The iPhone’s `AppModel` loads its Keychain identity and selected Mac. `ClientSession` manages the connection and reconnects. An unavailable identity blocks phone pairing and normal use. The Mac requires a persistent identity and an instance lock before starting its listeners.
3. `HelperServer` ties work to a paired identity. A new active phone can displace a previous one. Client request IDs and event sequences support resuming a request after a drop. A Mac restart can lose in-flight work.
4. `RequestCoordinator` selects a backend. `MacBackend` handles supported instant commands and routes other requests to the configured assistant. Coding backends require a project folder admitted by the Mac. Claude Code can surface approval prompts. Codex uses workspace-write execution and does not send interactive Codex approval dialogs through Tether.
5. Progress, questions and terminal answers update conversation cards. Completed text can sync to an opted-in phone. File and clipboard operations use separate exchange messages. Screen viewing and control have their own state and explicit stop paths.

When extending an operation, update both peers and their tests. Validate authorization on the Mac for each operation. A hidden iPhone button is insufficient. Handle stale requests after a reconnect or revocation. Never include access tokens or pairing payloads in an error shown to users.

## Build and check macOS

```sh
scripts/build-helper.sh
codesign --verify --deep --strict build/Tether.app
build/Tether.app/Contents/MacOS/TetherHelper --check
open build/Tether.app
```

The script stages a release bundle with the app icon, helper executables and Chrome extension, signs inner executables before the app and verifies the result before replacing the previous build. `SIGN_IDENTITY=-` requests an ad hoc local build. Set `SIGN_IDENTITY` to a valid local signing identity for repeatable development builds. `TETHER_BUILD_DIR` changes the output directory. `SWIFTPM_SCRATCH_PATH` isolates SwiftPM build products.

`--check` starts the bundled executable without opening a window, listening on the network or accessing live pairing data. It verifies packaged resources and exercises the shared Orbit drawing code. Follow it with a normal GUI launch on a logged-in desktop. A local signature alone does not provide notarization or a distributable installer.

The main helper normally listens on TCP 47800. Discovery uses `_tethermac._tcp`. Before switching builds, finish jobs, close screen sharing and quit the prior app from its menu. Changing path or signature can cause macOS to request fresh permissions.

## Build iPhone and widgets

```sh
brew install xcodegen
(cd iOS && xcodegen generate)
open iOS/Tether.xcodeproj
```

Edit `iOS/project.yml` for persistent project changes. Generated project and workspace state are ignored. For an independent fork, set a unique app ID, set the widget ID to the app ID plus `.widgets` and use the same team for both targets. Keep the shared Keychain access group consistent across both targets and the `TetherWidgetGroup` Info keys. Use a distinct group suffix if running multiple forks on one team.

For the standard build, both targets use `WidgetStatus.entitlements`. The app and extension share a minimal widget status record. The app’s private identity and transcripts should never be stored there. Optional APNs uses a separate application entitlement and provider configuration. See [job alerts](job-push.md).

```sh
xcodebuild -project iOS/Tether.xcodeproj -scheme Tether \
  -configuration Release -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO build
```

Use a physical phone for microphone, camera, Local Network, Control Centre, push, background behavior and real screen streaming. Choose the Tether scheme and the intended device explicitly. Do not use a daily driver for tests that reset app data.

## Test strategy

### Swift and relay

```sh
npm ci --prefix relay
npm test --prefix relay
node scripts/check-extension.mjs
swift test --no-parallel
swift test --filter refreshingPairingDuringApproval
swift test --filter fileExchangePairedRoundTrip
swift test --filter RelayEndToEnd
```

The relay tests start local workers. Swift relay integration tests can skip when Node or Wrangler is unavailable, so install relay dependencies before a release run and inspect the output for skips. Leave `TETHER_TEST_RELAY` and `TETHER_TEST_RELAY_TOKEN` unset for local tests. Use a disposable relay if explicitly testing remote infrastructure.

Test groups include RemoteCore, RemoteTransport, RemoteClient, MacTools, HelperCore and integration tests. Keep network tests serial. For an intermittent failure, retain the first failure, reproduce the test independently and rerun the complete suite. Check for a second process, network restrictions and worker startup errors before changing timeouts.

### UI tests

Use a disposable iOS simulator. The UI launch arguments reset app data in debug builds. Start the fake helper in a separate Terminal window and leave it running.

```sh
swift run FakeHelper
```

It serves scripted responses and sample screen content on port 47801. The local fixture writes a rotating test URL to `/tmp/tether-uitest.url`. Keep it out of issue reports. Choose an installed simulator identifier from the next command, then set `SIMULATOR_ID` in the shell.

```sh
xcrun simctl list devices available
xcodebuild test -project iOS/Tether.xcodeproj -scheme Tether \
  -destination "platform=iOS Simulator,id=$SIMULATOR_ID" \
  -only-testing:TetherUITests/FlowTests -only-testing:TetherUITests/SurfaceTests
```

Stop FakeHelper when finished. RealMacDemoTests are separate. They require explicit opt-in and a real pairing link, and can operate a real desktop. Keep them disabled in CI and on personal machines.

### Physical release checklist

| Check | Expected result |
| --- | --- |
| Fresh launch and repeat launch | Optional permissions can be deferred, the menu opens, resizing works and another copy cannot disrupt the active session |
| Pair, refresh during approval, revoke | Only a current code works. A revoked phone loses access |
| Voice on both devices | Partial text, quiet mode, spoken replies, denial, interruption and cancellation work. Test a Bluetooth route |
| Live screen | Viewing starts without control. Zoom, Touch, Trackpad, typing, rotation, closing and Mac-side stop work |
| File exchange | Test zero bytes, a normal file, size limit, duplicate, cancellation, reconnect and permission removal. The source file stays intact |
| Clipboard | Plain text copies once in either direction. Disabling access blocks future transfers |
| Chat sync | Enable one phone, reconnect, rename a test chat and verify that jobs and images remain separate |
| Agents and rules | Use a scratch project and harmless notifications. Review changes, cancellation, Private Mode and wake behavior |
| Network handoff | Pair locally first. Verify Wi-Fi to cellular through a test relay, offline behavior and recovery |
| Accessibility | Check VoiceOver labels, large text, Reduce Motion, keyboard focus and compact screens |

## Storage and service boundaries

Mac state lives in `~/Library/Application Support/Tether`, user defaults and Keychain. The support directory includes pairing records, history, routines, memory, usage and allowed folders. The app and helper use local sockets in the per-user temporary directory. iPhone histories are separated by Mac. Treat unencrypted exports, logs, chat records, screen captures and backups as private.

- The browser extension can operate across web pages. Review its permissions before enabling it. The manifest includes a public extension key to stabilize the extension identifier. Keep it consistent with `ChromeLink` and the native host registration.
- The optional [relay](../relay/README.md) forwards encrypted messages. The relay operator can observe connection metadata. Configure a password and keep it outside source control. Never point a public website deployment at the relay project.
- The Mac can forward requests and context to the chosen provider. Use fake accounts for development and avoid logging prompts, environment variables or clipboard text.
- For suspected unintended access, follow [SECURITY.md](../SECURITY.md).

## Website

```sh
npm ci --prefix relay
(cd website && node art/bundle.mjs && node art/check.mjs)
scripts/build-site.sh
python3 -m http.server 8080 --bind 127.0.0.1 --directory build/site
```

Open `http://127.0.0.1:8080/`. The mountain scene and Orbit fallback are local assets. The live mark uses a custom shader, lathed star, ring and satellite. The rendering loop follows the display clock and pauses offscreen. Scrolling drives the conversation, presentation and file transfer. The phone demo uses sample data without microphone or device access.

For performance testing, serve `website` locally instead of `build/site` and open `/art/performance.html` in a foreground tab. The harness reports animation-frame callbacks, WebGL draw cadence, 95th-percentile frame spacing, final slide index and horizontal overflow. Check both wide and narrow layouts. Frame callbacks measure scheduling cadence. The display may present fewer frames. Repeat with Reduce Motion and WebGL unavailable.

After editing `website/orbit.js`, rebuild the browser artifact and check the source meshes. The local offline bundle is generated for tests and the poster tool.

```sh
(cd website && node art/bundle.mjs && node art/check.mjs && \
  ../relay/node_modules/.bin/esbuild orbit.js --bundle --minify --outfile=vendor/orbit.min.js)
scripts/build-site.sh
```

Three.js r186 is vendored with [its license](../website/vendor/three-LICENSE.txt). The art sources are under `website/art`. Keep the deployed file list explicit. Never serve the repository root, an APNs key or relay secrets.

### Twiss production deployment

The website has its own Worker configuration, `website/wrangler.jsonc`. Only the fixed set of static files under `build/site` is deployed. The CI workflow verifies builds and has no production credentials. Maintainers with Twiss Cloudflare access can deploy a reviewed checkout manually. Forks must choose a different Worker name and their own domain before deploying.

```sh
scripts/build-site.sh
relay/node_modules/.bin/wrangler whoami
# Select the intended account via CLOUDFLARE_ACCOUNT_ID in your shell.
relay/node_modules/.bin/wrangler deploy --config website/wrangler.jsonc
curl -fsSL https://tether.twiss.app/ -o /dev/null
curl -fsSL https://tether.twiss.app/setup -o /dev/null
```

Check the setup link and mobile layout after deployment. If a release fails, redeploy the last verified checkout with the same website config. Relay changes require a separate review and deployment.

## Publishing a release

1. Start from a clean checkout, run the checks above and record the commit, environment and hardware tested. Keep test failures and unverified cases visible.
2. Review staged paths, executable modes, third-party notices and generated assets. Never publish a development machine’s private captures, files shared with a phone, local environment, relay credentials or signing profiles.
3. Publish a source preview with explicit build requirements. If distributing binaries later, verify signing and entitlements, complete Mac notarization and stapling, validate update behavior and test iOS distribution with the intended team and profiles.
4. Document known limitations, a rollback path and any storage migrations. Verify all public links from a signed-out session.
