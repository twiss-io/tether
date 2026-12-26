# Mac release guide

Both paths build a disk image for Apple silicon Macs running macOS 26 or later. Choose one signing method for a given version. The website can point to the latest published release if every full release includes an asset named `Tether.dmg`.

## GitHub Actions

The [Tether Mac release workflow](../.github/workflows/mac-release.yml) runs manually on `twiss-io/tether` from `main`. It creates a draft release. It does not publish the installer or deploy the website.

1. In repository settings, create the `mac-release` environment. Restrict deployments to the `main` branch and add a trusted reviewer. Keep these credentials out of ordinary test jobs and pull requests.
2. Add three environment secrets. Use `MAC_CERT_P12_BASE64` for the Base64-encoded Developer ID Application certificate with its private key, `MAC_CERT_PASSWORD` for the export password and `ASC_KEY_P8_BASE64` for the Base64-encoded App Store Connect team key.
3. Set the environment variables `APPLE_TEAM_ID`, `ASC_KEY_ID` and `ASC_ISSUER_ID` for that same Apple team.
4. Set a new numeric version such as `1.0.0` in `CFBundleShortVersionString` and increment `CFBundleVersion` for each new build in [Info.plist](../Sources/TetherHelper/Info.plist). After the merged commit passes Tether checks, select **Actions → Tether Mac release → Run workflow** on `main`.
5. Download the draft assets, run `shasum -a 256 -c Tether.dmg.sha256` alongside the disk image and test the installer on a clean Mac. After review, publish the draft as a full release and mark it Latest. Verify the [download](https://github.com/twiss-io/tether/releases/latest/download/Tether.dmg) while signed out before linking it from the website.

## Local signing

`scripts/release-mac.sh` builds, signs and notarizes `Tether-<version>-arm64.dmg` on a maintainer’s Mac. This option keeps signing credentials in the local keychain and does not require GitHub secrets. Forks should choose their own team and bundle identifier.

### One-time setup

1. Double-click the team's Developer ID `.p12` file, enter its password and add it to the **login** keychain.
2. Check that it is there. Confirm that the listed team matches your Apple Developer membership.

   ```sh
   security find-identity -v -p codesigning | grep "Developer ID Application"
   ```

3. Save the notary credentials in the keychain. Use an App Store Connect API key with the Developer role. The key file must stay outside the checkout.

   ```sh
   xcrun notarytool store-credentials tether-notary --key /path/to/AuthKey.p8 --key-id KEY_ID --issuer ISSUER_ID
   ```

### Make a release

1. Merge the release to `main`, run the checks in the [developer guide](developer-guide.md) and start from a clean checkout.
2. Replace `YOUR_TEAM_ID` with your 10-character Apple Team ID and use a new version number.

   ```sh
   TETHER_TEAM_ID=YOUR_TEAM_ID scripts/release-mac.sh 1.0.0
   ```

3. Copy the installer to a Mac that has never run Tether. Open it, drag Tether to Applications and launch it. Confirm Gatekeeper accepts the app. macOS may ask you to confirm opening a downloaded app.
4. Rename the verified disk image to `Tether.dmg` for upload to the matching GitHub release and include the printed SHA-256.

The installer needs Apple silicon and macOS 26 or newer. There is no automatic updater, so people download each new version.

### Rehearse without a Developer ID certificate

```sh
TETHER_NOTARIZE=0 scripts/release-mac.sh 1.0.0
```

This uses a local development identity, sends nothing to the notary and names the file `-rehearsal`. Other Macs will block it, so don't share it.

## After switching from a source build

macOS ties permissions to the signature. Someone moving from a source build to the installer may need to grant Accessibility, Screen Recording and other permissions again.
