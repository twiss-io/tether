# Mac release guide

`scripts/release-mac.sh` builds, signs and notarizes `Tether-<version>-arm64.dmg` on a maintainer's Mac. It does not publish anything. Signing happens locally because this repository is public: the certificate and Apple credentials stay in the keychain and are never added to GitHub.

Forks can use the same script with their own team through `TETHER_TEAM_ID` (the 10-character Team ID), and should also choose their own bundle identifier.

## One-time setup

1. Double-click the team's Developer ID `.p12` file, enter its password and add it to the **login** keychain.
2. Check that it is there. The output should name TWISS PTE. LTD.

   ```sh
   security find-identity -v -p codesigning | grep "Developer ID Application"
   ```

3. Save the notary credentials in the keychain. Use an App Store Connect API key with the Developer role. The key file must stay outside the checkout.

   ```sh
   xcrun notarytool store-credentials tether-notary --key /path/to/AuthKey.p8 --key-id KEY_ID --issuer ISSUER_ID
   ```

## Make a release

1. Merge the release to `main`, run the checks in the [developer guide](developer-guide.md) and start from a clean checkout of the latest `main`. The script refuses anything else.
2. Run the script with a new version number:

   ```sh
   scripts/release-mac.sh 1.0.0
   ```

3. Copy the installer to a Mac that has never run Tether. Open it, drag Tether to Applications and launch it. macOS may ask you to confirm opening a downloaded app, but it should not block it or say the developer is unknown.
4. Copy the verified disk image as `Tether.dmg` and upload it to a full GitHub release tagged on the printed commit. Include the printed SHA-256. With that name, the website can always link to `releases/latest/download/Tether.dmg`.

The installer needs Apple silicon and macOS 26 or newer. There is no automatic updater, so people download each new version.

## Rehearse without a certificate

```sh
TETHER_NOTARIZE=0 scripts/release-mac.sh 1.0.0
```

This uses a local development identity, sends nothing to the notary and names the file `-rehearsal`. Other Macs will block it, so don't share it.

## After switching from a source build

macOS ties permissions to the signature. Someone moving from a source build to the installer may need to grant Accessibility, Screen Recording and other permissions again.
