# Code signing and security

BeatBorder is a local, open-source desktop app. It is not sold through the App Store and does not use a paid Apple Developer ID yet.

## Current release builds

Mac builds are **ad-hoc signed**, not Developer ID signed and not notarized by Apple. That is why macOS Gatekeeper shows the “Apple cannot check it for malicious software” message on first launch.

This does **not** mean the app needs the App Store. It means macOS cannot verify a paid developer identity. You can inspect and build every line yourself from this repository.

### Open an unsigned build

1. Unzip `BeatBorder.zip` and drag **BeatBorder.app** to Applications.
2. Double-click it. If macOS blocks it, click **Done**.
3. Open **System Settings → Privacy & Security**.
4. Scroll down to the security notice and click **Open Anyway** next to BeatBorder.
5. Confirm once. macOS remembers your choice.

If the app was downloaded by a browser, you can also remove the quarantine flag for this copy:

```sh
xattr -dr com.apple.quarantine /Applications/BeatBorder.app
```

Only do this for a build whose source and checksum you trust.

### Verify the download

Check the signature and bundle identifier:

```sh
codesign -dv --verbose=4 /Applications/BeatBorder.app
codesign --verify --deep --strict /Applications/BeatBorder.app
```

An ad-hoc build reports `Signature=adhoc` and `Identifier=local.beatborder.app`. A future Developer ID build will report an Apple team identifier instead.

Verify the release zip checksum against the `.sha256` file attached to the GitHub release:

```sh
shasum -a 256 BeatBorder.zip
cat BeatBorder.zip.sha256
```

The two hashes must match.

### Build it yourself

You need only the Xcode Command Line Tools:

```sh
git clone https://github.com/johansimn/BeatBorder.git
cd BeatBorder
./build.sh
open build/BeatBorder.app
```

`./package.sh` builds a universal Apple silicon + Intel zip. `./tools/shadercheck.sh` compiles the Metal shader offline, and `./beatbench.sh check` runs the beat detector and light engine against synthetic songs without audio access.

## Permissions and privacy

BeatBorder asks for two macOS permissions:

- **System Audio Recording**: a private Core Audio process tap on Spotify and Apple Music only. It makes no microphone recording, does not capture other apps, and keeps audio in memory only. Nothing is written to disk.
- **Automation / Apple Events** (Spotify or Apple Music): reads the current song and album art, and lets the menu controls play, pause and skip.

The app does not record screen video or audio. Its only network use is fetching album art from Spotify’s CDN or the local music app. The source is in [`Sources/AudioTap.swift`](../Sources/AudioTap.swift), [`Sources/BeatDetector.swift`](../Sources/BeatDetector.swift) and [`Sources/Overlay.swift`](../Sources/Overlay.swift).

## For maintainers: Developer ID release

To remove the Gatekeeper warning, sign and notarize a release with an Apple Developer ID:

```sh
codesign --force --deep --options runtime --timestamp \
  --sign "Developer ID Application: YOUR NAME (TEAMID)" build/BeatBorder.app
xcrun notarytool submit dist/BeatBorder.zip --keychain-profile beatborder --wait
xcrun stapler staple build/BeatBorder.app
```

Then rebuild the zip, publish `BeatBorder.zip` and `BeatBorder.zip.sha256` on the GitHub release, and update `Casks/beatborder.rb` with the new version and SHA-256.
