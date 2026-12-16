# Install BeatBorder

## macOS 26 (Tahoe) or newer

### Homebrew cask

From a clone of this repository:

```sh
brew install --cask ./Casks/beatborder.rb
```

Or add this repository as a tap and install the cask by name:

```sh
brew tap johansimn/beatborder https://github.com/johansimn/BeatBorder
brew install --cask johansimn/beatborder/beatborder
```

The cask points at `BeatBorder.zip` on the matching GitHub release. BeatBorder is ad-hoc signed, so after the first launch follow the one-time **Open Anyway** steps in [`SIGNING.md`](SIGNING.md).

### Direct download

1. Download `BeatBorder.zip` from the [latest release](https://github.com/johansimn/BeatBorder/releases/latest) and its `.sha256` file.
2. Verify the checksum: `shasum -a 256 BeatBorder.zip`.
3. Unzip and drag **BeatBorder.app** into Applications.
4. Open it and follow the one-time Gatekeeper steps in [`SIGNING.md`](SIGNING.md).

You need the **Spotify desktop app** or **Apple Music**. BeatBorder reads Spotify’s or Apple Music’s own output with a Core Audio process tap. It uses no microphone, records no audio, and saves no screen recording.

### Build from source

```sh
git clone https://github.com/johansimn/BeatBorder.git
cd BeatBorder
./build.sh
open build/BeatBorder.app
```

`./package.sh` creates a universal zip in `dist/BeatBorder.zip` and writes `dist/BeatBorder.zip.sha256`.

## Windows preview

Download **BeatBorder-Windows-x64.zip** or **BeatBorder-Windows-ARM64.zip** from the [Windows release](https://github.com/johansimn/BeatBorder/releases/tag/v1.2-windows), unzip it, and run `BeatBorder.exe`. SmartScreen may warn because the build is unsigned: choose **More info → Run anyway**.

A WinGet manifest is not published yet. Until it is, the zip is the supported install path.

## Linux preview

See [`linux/README.md`](../linux/README.md). The Linux build is a separate preview and is not packaged as a single binary yet.
