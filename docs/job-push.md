# Task alerts on iPhone

The standard build uses local alerts for answers and questions received while the phone app is running in the background. iOS may suspend it. Background voice is independent of notifications.

## Optional developer push configuration

This path is for a developer’s own trusted Mac and iPhone only. It sends directly to Apple. Never distribute a provider key or put it in source control, the app bundle or shared folders. A shipping product needs a separate managed provider. The alert contains a generic title, a generic instruction and the random request ID. No question text, workspace name, screenshot or user response is included.

1. Use a push-enabled provisioning profile for your iPhone app ID (default `io.tethermac.app`). Generate the project with XcodeGen from the iOS directory. Set `TETHER_APP_ENTITLEMENTS=Push.entitlements` and `TETHER_PUSH_ENV=development` for the development app build. Use `production` with a matching distribution profile. Leave the widget entitlement unchanged.
2. On the trusted developer Mac, provide the helper process with `TETHER_APNS_KEY_FILE` pointing to an owner-only, topic-scoped Apple APNs .p8 key outside the repo, `TETHER_APNS_TEAM_ID` and `TETHER_APNS_KEY_ID`. Set `TETHER_APNS_TOPIC` to your iPhone bundle ID if you changed it. The provider reads the file at startup. A missing configuration leaves local alerts available.
3. On the paired iPhone open Settings → Notifications. Grant notification permission and enable Push from this Mac. Each Mac requires its own opt-in. The phone sends its APNs token on the paired connection. The Mac keeps the token in memory until revoked or restarted. Changes made offline take effect after reconnection.
4. Start a long-running task on the phone. Lock it with hands-free off and wait for a question or completion. Open the alert and confirm it navigates to the request. Verify notification content stays generic. Test failed, cancelled and completed tasks. Cancellation does not generate a push. Repeat with pairing revoked and in Private Mode to check that no new pushes are generated.

Registration confirms the Mac accepted a token. Delivery depends on Apple and the device. A provider failure disables that registration until the phone registers again. APNs delivery is best effort. There is no queued retry. Check the conversation for definitive task status.
