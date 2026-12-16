# FreeTube for iOS (unofficial)

Runs FreeTube's renderer in a `WKWebView`, with a small Swift app taking over the jobs of Electron's main process.

## Building

Needs a Mac with Xcode 16 or newer, Node.js and pnpm.

```sh
pnpm install
pnpm run build:ios
```

This creates an unsigned `build/ios/FreeTube.ipa`. Install it with SideStore, which signs it with your Apple ID.

`_scripts/build-ios.sh --with-my-data` additionally packs the data of the FreeTube app on your Mac into the app,
as `build/ios/FreeTube-with-my-data.ipa`. It gets merged into the data on the phone once, at the next start.
Don't share that file, as it contains your subscriptions and history.

To run it from Xcode instead, run `_scripts/build-ios.sh --web-only` and open `ios/FreeTube.xcodeproj`.

## How it fits together

| Electron | iOS |
| --- | --- |
| `src/preload/interface.js` | `src/ios/bridge.js`, which provides the same `window.ftElectron` |
| Header rewriting in `src/main/index.js` | `YouTubeRequest.swift` and `AppSchemeHandler.swift`. `bridge.js` sends every cross-origin `fetch()` to them |
| `src/main/poTokenGenerator.js` | `PoTokenGenerator.swift` |
| NeDB files in the main process | NeDB in the renderer, with `src/ios/nativeStorage.js` storing the files in Application Support |

Changes in the shared code are behind `process.env.IS_IOS`. When upstream changes one of the files on the left,
check whether the one on the right needs the same change.

## Updating to a new FreeTube version

```sh
git fetch upstream
git merge upstream/development
pnpm install
pnpm run build:ios
```

## Differences from the desktop app

- No proxy, external player and experimental settings, and only one window
- `freetube://https://www.youtube.com/watch?v=…` links open in the app, so a Shortcut can be used to share videos to it
