# Marquee

A native Apple TV client for [AList](https://github.com/AlistGo/alist) servers, with a companion macOS app.

Marquee turns the files on your AList server into a library you can browse from the couch.

- **Gallery.** Shows and movies appear as poster shelves using TMDB metadata, with a *Watching* row that tracks started series until you've seen every episode. *Search Metadata* on a title's page picks another match.
- **Shared metadata.** An AList server built from [`tvos-server`](https://github.com/kuroega/alist/tree/tvos-server) keeps the TMDB matches and details, so one device looks a title up and the others reuse it. With other servers each device keeps its own.
- **Files.** *Recents* and a full *Browse* view of your storages.
- **Player.** Built on VLCKit, so MKV, HEVC, multiple audio tracks and styled (libass) subtitles play natively. Each video can also be switched to mpv (MPVKit) or Apple's AVPlayer from the player's engine menu, and keeps that choice.
- **Top Shelf.** Your *Watching* shows on the tvOS home screen.
- **iCloud sync.** Resume points, watched marks, recent files and per-video player choices sync between the Apple TV and the Mac (opt-in, see below).

> Marquee is an unofficial, community client. It is not affiliated with the AList project.

## Requirements

- Xcode with the tvOS 17+ SDK
- An AList v3 server. Release builds accept only HTTPS. Debug builds also allow HTTP on private/local addresses for testing.
- A TMDB API key for Gallery metadata (optional, but Gallery is empty without it)
- An [OpenSubtitles](https://www.opensubtitles.com) API key or an [Assrt](https://assrt.net) API token to search subtitles online (optional, both free). Type it in the player under *Subtitles › Find Subtitles Online › Services*, or build it in with `Config/Subtitles.local.plist.example`. An AList server built from [`tvos-server`](https://github.com/kuroega/alist/tree/tvos-server) can keep the keys for every device instead: an admin adds them under *Settings › Global*

## Getting started

```sh
git clone --recurse-submodules https://github.com/kuroega/marquee.git
cd marquee
cp Config/TMDB.local.plist.example AListTV/Resources/TMDB.local.plist   # add your TMDB key
cp Config/Signing.local.xcconfig.example Config/Signing.local.xcconfig   # add your team and bundle ID prefix
open AListTV.xcodeproj
```

Signing comes from `Config/Signing.xcconfig`, which picks up your git-ignored `Config/Signing.local.xcconfig`. Set `DEVELOPMENT_TEAM` to your team ID and `MARQUEE_BUNDLE_ID_PREFIX` to a bundle ID your team can register; the Top Shelf extension and App Group are derived from it. The Simulator builds without it. Then run the `AListTV` scheme on an Apple TV or the tvOS Simulator.

### iCloud sync

Watch history syncs through the user's private CloudKit database when the build turns it on. Set `MARQUEE_ICLOUD = YES` in `Config/Signing.local.xcconfig`: both apps then use the container `iCloud.<bundle ID prefix>`, and the Mac app is signed with your Apple Development certificate instead of ad hoc. Your team's App IDs need iCloud (CloudKit) with that container and Push Notifications; automatic signing sets them up on the first build.

What syncs: resume points, watched marks, *Recents* and the engine picked per video. A file is matched across devices by username, file name and size rather than by server address or folder, so a device on Tailscale shares history with one on the LAN, and a video moved to another folder on the server keeps its history. Files a device never learned the size of match by path. What stays on each device: library folders, scans, exclusions and the opening/ending skip set for each folder. TMDB metadata is shared through the AList server, not iCloud.

## macOS app

The `MarqueeMac` scheme builds a native macOS 15+ app. It reuses the tvOS app's view models, AList client, gallery database and player engines, and has its own Mac interface in `MarqueeMac/`:

- **Library window.** A sidebar with Home, Movies, TV Shows, Unwatched, Recents, Browse and your library folders. Posters lift on hover, and right-clicking a poster offers Play, Mark as Watched, Show in Browse, Fix Match… and more. Grids are searchable and their poster size is adjustable.
- **Fixing matches.** Fix Match… searches TMDB for the right title, previews the file renames it calls for and applies the match, with or without renaming. When Refresh Metadata finds no exact match, the app offers the closest matches.
- **Excluding.** Right-click a poster, an episode or a file or folder in Browse to exclude it from the library: it leaves the shelves and isn't looked up on TMDB. Settings → Library lists exclusions and lets you include them again.
- **Browse.** A sortable Finder-style table with a path bar. Double-click to open, and right-click a folder to add it to the library.
- **Player window.** A separate, resizable window with native full screen. The controls appear when you move the pointer and hide while playing. There's a scrubber with a hover time preview, and menus for audio, subtitles (including delay), skipping the opening and ending, the playback engine and other videos in the folder.
- **Keyboard.** In the player, Space or K plays and pauses, ← → or J L skip 10 s (30 s with Shift) and F toggles full screen. In the menu bar, ⌘1–⌘6 switch sections, ⌘[ goes back, ⌘R refreshes and the Playback menu has the rest.
- **Settings (⌘,).** Account, library folders, exclusions and metadata, auto-play and subtitle appearance.

VLCKit, mpv and AVPlayer all build for the Mac because VLCKit and MPVKit ship macOS slices. mpv is the Mac's default engine: it decodes with VideoToolbox, while VLCKit's macOS build sends every HTTP request through the system proxy and ignores its bypass list. VLC can still be picked per video from the player's gear menu. On macOS, MPVKit also needs its `Libluajit` binary target, which the tvOS build skips. The build is signed to run locally, so it needs no team or provisioning profile (unless iCloud sync is on). Run the `MarqueeMac` scheme with *My Mac* as the destination, or build from the command line:

```sh
xcodebuild -project AListTV.xcodeproj -scheme MarqueeMac -destination 'platform=macOS' build
```

The Mac app icon is generated from the tvOS icon layers. After changing the tvOS icon, run `swift scripts/make-mac-icon.swift` from the repo root.

The Mac app has all of the tvOS app's features except Top Shelf and Dolby Vision display switching, which only exist on tvOS (macOS handles HDR output itself), and the player's diagnostics overlay.

## iPhone and iPad app (preview)

The `MarqueeiOS` scheme builds an iOS 17+ app for iPhone and iPad from the same shared code, with its own touch interface in `MarqueeiOS/`:

- **Tabs.** Gallery, Files, Recents and Settings, each with its own navigation stack, so every screen has a back button and swipe-back.
- **Gallery.** Shelves that scroll sideways with See All, and searchable poster grids with three columns on an iPhone in portrait and more on wider screens. A title page has a full-width Play button, a Version menu for movies with several files, and episodes by season for shows. Long-press a poster for Mark as Watched, Show in Files and Exclude.
- **Files.** A folder list; long-press a folder to add it to the library, or use the ⋯ menu to sort and refresh.
- **Player.** For now the tvOS player, scaled to fit the screen, with a close button. Its buttons and panels work by touch. Gestures, Picture in Picture and background audio are still to come.

The iOS app icon is generated from the tvOS icon layers too: run `swift scripts/make-ios-icon.swift` from the repo root.

## Repository layout

| Path | Contents |
| --- | --- |
| `AListTV/` | tvOS app sources (SwiftUI). The models, services and player engines are shared with the macOS app, and `App/PlatformCompat.swift` holds the platform shims. |
| `MarqueeMac/` | The macOS app's interface |
| `MarqueeiOS/` | The iPhone and iPad app's interface |
| `AListTVTopShelf/` | Top Shelf extension |
| `AListTVTests/`, `AListTVUITests/` | Unit and UI tests |
| `Config/` | Info.plists, entitlements, TMDB config template |
| `specs/` | Behavior spec, API contract and test traceability |
| `alist/` | AList server ([kuroega/alist@tvos-server](https://github.com/kuroega/alist/tree/tvos-server)), as a git submodule for local backend testing |

[ARCHITECTURE.md](ARCHITECTURE.md) shows how the tvOS and macOS apps share these sources and where they differ.

The submodule is only needed to run a local test backend. The app itself talks to any AList server through the standard HTTP API. To build and run that backend and validate on a device, see [RUNBOOK.md](RUNBOOK.md) (in Chinese).

Update the submodule to the latest server branch with:

```sh
git submodule update --remote alist
```

## Contributing

Bug reports and pull requests are welcome. [CONTRIBUTING.md](CONTRIBUTING.md) covers the branch, commit and review workflow, plus how server changes and submodule bumps are handled.

## Acknowledgements

- [AList](https://github.com/AlistGo/alist), the file server this app is a client for
- [VLCKit](https://code.videolan.org/videolan/VLCKit), the default media playback engine (LGPL-2.1)
- [MPVKit](https://github.com/mpvkit/MPVKit), the libmpv/FFmpeg build behind the mpv engine (LGPL-3.0 build)
- [TMDB](https://www.themoviedb.org), which supplies the metadata and artwork. This product uses the TMDB API but is not endorsed or certified by TMDB.
- [OpenSubtitles](https://www.opensubtitles.com) and [Assrt](https://assrt.net), the services behind the online subtitle search.

## License

Marquee is released under the [MIT License](LICENSE). The `alist` submodule is a separate work under its own [AGPL-3.0 license](https://github.com/AlistGo/alist/blob/main/LICENSE).
