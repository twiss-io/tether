# Mac release guide

`scripts/release-mac.sh` builds, signs and notarizes `Tether-<version>-arm64.dmg` on a maintainer’s Mac, then signs the final disk image and update feed with [Sparkle](https://sparkle-project.org/documentation/). It does not publish anything. Signing happens locally because this repository is public: the certificate and Apple credentials stay in the keychain and are never added to GitHub.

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

4. Before the **first** updater-enabled release, run `scripts/prepare-sparkle.sh --setup` on the signing Mac. This verifies the pinned Sparkle distribution and creates or reuses an update signing key in the login Keychain under the account `io.tethermac.helper`. Back it up securely using Sparkle’s key export process. Never commit it. If moving machines, restore the existing key before making another release. The build reads the public key and stops if the key is missing.

## Make a release

1. Merge the release to `main`, run the checks in the [developer guide](developer-guide.md) and start from a clean checkout of the latest `main`. The script refuses anything else.
2. Run the script with a new version number:

   ```sh
   scripts/release-mac.sh 1.0.1
   ```

3. Copy the installer to a Mac that has never run Tether. Open it, drag Tether to Applications and launch it. macOS may ask you to confirm opening a downloaded app, but it should not block it or say the developer is unknown.
4. On the printed commit, prepare a draft GitHub release tagged `v<version>`, for example `v1.0.1`. Attach **both** files from `build/release`. Rename the disk image to `Tether.dmg` and the corresponding `Tether-<version>-arm64.appcast.xml` to `appcast.xml`. Do not edit either file. Include the printed SHA-256 and describe the changes in the release notes.
5. Publish the reviewed release as the latest full release. Check that both assets download while signed out. On a Mac running the previous updater-enabled build, choose **Tether → Check for Updates…**, verify the offered version, install and relaunch. Check the installed version, pairing and history. A second check should show no update.

The installer needs Apple silicon and macOS 26 or newer. The 1.0.0 app predates this checker, so its users need to install an updater-enabled version once from the website. Subsequent checks use the latest public release in `twiss-io/tether`. The signed feed points to that version’s specific disk image. A newer release without a feed offers a manual download. Forks must change the repository URLs in the checker and both packaging scripts to publish their own updates.

## Rehearse without a certificate

```sh
TETHER_NOTARIZE=0 scripts/release-mac.sh 1.0.1
```

This uses a local development identity and a throwaway update verification key, sends nothing to the notary and names the file `-rehearsal`. Other Macs will block it, so don't share it.

## After switching from a source build

macOS ties permissions to the signature. Someone moving from a source build to the installer may need to grant Accessibility, Screen Recording and other permissions again.
