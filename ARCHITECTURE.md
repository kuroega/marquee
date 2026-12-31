# Architecture

Marquee is one Xcode project (`AListTV.xcodeproj`) that builds an Apple TV app, its Top Shelf extension and a macOS app from mostly the same Swift sources. This page shows what each target compiles, which layers are shared, and where the two platforms do things differently.

## Targets and source folders

The project uses synchronized folders: every Swift file in a folder belongs to the targets that list the folder, minus a short exception list.

```mermaid
flowchart TB
    subgraph folders["Source folders"]
        AListTV["AListTV/<br/>models, services, view models,<br/>player engines, tvOS views"]
        MarqueeMac["MarqueeMac/<br/>Mac views, windows, menus"]
        Shared["Shared/<br/>TopShelfWatching.swift"]
        TopShelfSrc["AListTVTopShelf/<br/>ContentProvider.swift"]
    end

    subgraph targets["Targets"]
        TV["AListTV<br/>tvOS app"]
        Mac["MarqueeMac<br/>macOS app"]
        TS["AListTVTopShelf<br/>tvOS app extension"]
        Tests["AListTVTests / AListTVUITests"]
    end

    subgraph packages["Binary packages"]
        MPV["MPVKit<br/>LGPL build"]
        VLC["VLCKit 4"]
    end

    AListTV --> TV
    AListTV -- "all but AListTVApp.swift,<br/>Assets, entitlements" --> Mac
    MarqueeMac --> Mac
    Shared --> TV
    Shared --> Mac
    Shared --> TS
    TopShelfSrc --> TS
    TV -. embeds .-> TS
    Tests -. test .-> TV

    MPV --> TV
    MPV --> Mac
    VLC --> TV
    VLC --> Mac
```

- **`AListTV/`** holds almost all the code. The Mac target compiles the whole folder except the tvOS entry point (`App/AListTVApp.swift`), the asset catalog and the entitlements (see `membershipExceptions` in the project file).
- **`MarqueeMac/`** is only the Mac interface. It has no models or services of its own.
- **`MarqueeiOS/`** is only the iPhone and iPad interface, built the same way: the `MarqueeiOS` target compiles `AListTV/` minus the same exceptions, plus this folder. Until it has a touch player, it presents the shared tvOS `PlayerView` laid out at 1920×1080 and scaled to fit. It also keeps downloads for offline playback: `DownloadStore` (`IOSDownloads.swift`) runs a background `URLSession` and implements `LocalMediaProviding`, which `PlayerCoordinator` asks for a local copy before it requests a stream.
- **`Shared/`** is the Top Shelf snapshot store. All three targets build it, and the app and extension exchange the *Watching* snapshot through an App Group.
- **MPVKit is linked before VLCKit** in both apps, so libmpv binds to MPVKit's FFmpeg and libplacebo rather than VLCKit's copies (see [AGENTS.md](AGENTS.md)).

## Layers

The two apps share everything below the view layer. Each app has its own entry point and views, and both create the same `AppContainer`.

```mermaid
flowchart TB
    subgraph tvui["tvOS interface · AListTV/Features/*View.swift"]
        TVApp["AListTVApp<br/>WindowGroup"]
        TVViews["HomeView · GalleryView · GalleryDetailView<br/>BrowserView · RecentsView · ConnectionView<br/>PlayerView · MediaCoverFlow"]
    end

    subgraph macui["macOS interface · MarqueeMac/"]
        MacApp["MarqueeMacApp<br/>library Window · player Window · Settings"]
        MacViews["MacRootView · MacLibraryView · MacGalleryViews<br/>MacTitleDetailView · MacFilesViews · MacConnectionView<br/>MacPlayerView · MacMatchPicker · MacCommands"]
    end

    subgraph shared["Shared · AListTV/"]
        Container["AppContainer<br/>routing, session, dependency wiring"]
        VMs["View models<br/>ConnectionViewModel · BrowserViewModel<br/>RecentsViewModel · GalleryViewModel · GalleryNavigator<br/>GalleryMatchPickerModel"]
        Player["PlayerCoordinator<br/>engine choice, resume, subtitles,<br/>skip opening/ending, autoplay"]
        Engines["Engine adapters behind PlayerControlling<br/>MPVPlayerControllerAdapter · VLCPlayerControllerAdapter<br/>NativePlayerControllerAdapter (AVPlayer)"]
        Services["Services<br/>AListClient · TMDBClient · CredentialStore<br/>GalleryDatabase (SQLite) · SharedMetadataStore<br/>LibraryScanner · MediaNameParser"]
        Stores["Local stores (UserDefaults)<br/>PlaybackProgressStore · RecentItemsStore<br/>PlaybackEngineStore · SkipSegmentsStore · SubtitleAppearanceStore"]
        Sync["WatchHistorySync · CloudWatchHistoryTransport<br/>CloudKit, opt-in"]
        Compat["App/PlatformCompat.swift<br/>PlatformView · PlatformImage · HostedPlatformView"]
    end

    TVApp --> Container
    MacApp --> Container
    TVViews --> VMs
    TVViews --> Player
    MacViews --> VMs
    MacViews --> Player
    Container --> VMs
    Container --> Player
    Container --> Sync
    VMs --> Services
    Player --> Engines
    Player --> Stores
    Player --> Services
    Sync --> Stores
    Engines --> Compat
    TVViews --> Compat
    MacViews --> Compat
```

The tvOS views still compile into the Mac app, because they live in `AListTV/`, but the Mac app never shows them. `PlatformCompat.swift` gives tvOS-only modifiers such as `keyboardType`, `fullScreenCover` and `onPlayPauseCommand` no-op Mac stand-ins so they build. The Mac views reuse small shared pieces of the tvOS view layer: `Theme`, `GalleryPalette`, `BrowserFileBadge` and `GalleryCardInfo`.

## Playback

Both apps drive playback through `PlayerCoordinator`. Only the stage that shows the video and controls is per platform.

```mermaid
sequenceDiagram
    participant UI as PlayerView (tvOS) or MacPlayerView (Mac)
    participant PC as PlayerCoordinator
    participant API as AListClient
    participant Eng as Engine adapter
    participant St as Local stores

    UI->>PC: play(object)
    PC->>API: file detail and raw URL
    PC->>St: resume point, engine override, skip opening/ending
    PC->>PC: pick engine: override, AVPlayer for Dolby Vision, else mpv
    PC->>Eng: load(url), seek past opening or to resume point
    Eng-->>UI: videoView (UIView or NSView), time, tracks
    UI->>PC: subtitle, audio, engine, skip and autoplay choices
    PC->>St: save progress, choices
    PC->>PC: ending reached, so play the next file in the folder
```

- **Engines.** mpv is the automatic engine on both platforms (`PlaybackEngine.standard`). The coordinator switches to AVPlayer when the server offers a Dolby Vision stream and the device can decode it, and the viewer can pick VLC, mpv or AVPlayer per video.
- **Video surface.** Each adapter exposes a `PlatformView`: a `UIView` on tvOS, an `NSView` on macOS. The views host it with `HostedPlatformView`.
- **Input.** tvOS handles the Siri Remote with focus, `onMoveCommand` and the Menu key in `PlayerView`. The Mac player uses pointer hover, `onKeyPress` (Space/K, ←/→, J/L, F) and menu-bar commands in `MacCommands.swift`.

## Where the platforms differ

| Area | tvOS | macOS | How |
| --- | --- | --- | --- |
| Entry point and windows | `AListTVApp`: one `WindowGroup`, the player as a full-screen cover | `MarqueeMacApp`: library window, separate player window, Settings window | Separate files. `AListTVApp.swift` is excluded from the Mac target. |
| Navigation | Focus-driven shelves with a spotlight backdrop and *See All* walls | Sidebar sections, searchable grids, a Finder-style Browse table, context menus | Separate view layers over the same `GalleryViewModel` and `BrowserViewModel`. |
| Player controls | Glass panels for subtitles, audio, appearance, skip opening/ending, engine and diagnostics, plus Cover Flow of the folder | Hover controls with menus for audio, subtitles and delay, skip opening/ending, engine, and other videos in the folder | `PlayerView.swift` and `MacPlayerView.swift` over the same `PlayerCoordinator`. |
| Native types | `UIView`, `UIImage` | `NSView`, `NSImage` | `PlatformView` and `PlatformImage` typealiases in `PlatformCompat.swift`. |
| Audio session | `AVAudioSession` set to `.playback` | Not needed | `#if !os(macOS)` in the engine adapters and `NowPlayingCenter`. |
| HDR / Dolby Vision | AVPlayer sets the display's `preferredDisplayCriteria` | macOS manages HDR output on its own | `#if !os(macOS)` in `NativePlayerControllerAdapter`. |
| App lifecycle | `UIApplication` notifications; mpv pauses and turns off video in the background | `NSApplication` notifications | `#if canImport(UIKit)` in the mpv adapter and `CloudWatchHistoryTransport`. |
| Top Shelf | Extension reads the *Watching* snapshot from the App Group | None. The snapshot is saved but no shelf is reloaded. | `#if canImport(TVServices)` in `App/TopShelf.swift`. |
| Sync state file | Caches directory, because tvOS may purge Application Support | Application Support | `#if os(tvOS)` in `WatchHistorySync`. |

## Shared metadata

The app searches and matches on TMDB, and the AList server keeps the results, so every device signed in to that server uses the same ones.

```mermaid
sequenceDiagram
    participant VM as GalleryViewModel
    participant DB as GalleryDatabase (on device)
    participant SV as AList server
    participant T as TMDB

    VM->>DB: load known matches, show them
    VM->>SV: ask for changes and for unmatched titles
    SV-->>VM: matches other devices saved
    VM->>T: search only for titles the server doesn't have
    VM->>DB: save
    VM->>SV: save for the other devices
```

- **What is stored.** Matches, movie, show and season details, and genre names, one set per TMDB language. Devices share only when they use the same metadata language. Artwork files still come from TMDB's image servers and are cached on each device.
- **When it syncs.** After a scan, when the gallery appears, and when the app becomes active, at most once a minute. *Update Library* and *Rescan All* always sync. Details come from memory, then the server, then TMDB. An old server copy is shown at once and renewed in the background.
- **Changes on two devices.** Every saved entry has a revision. A save based on an older revision is refused and the app takes the server's copy, except for a match the viewer picked or refreshed, which replaces it.
- **Refresh and clean-up.** *Refresh Metadata* and *Search Metadata* replace the title's entry on the server. *Clean Up & Refresh* deletes everything on the server, which needs an administrator. Other devices then look their titles up again and keep the old posters until they have new ones.
- **Older servers.** The store is part of the [`tvos-server`](https://github.com/kuroega/alist/tree/tvos-server) fork. With any other AList server the metadata stays on the device.

The code is in `Core/TMDB/SharedMetadata.swift` and `GalleryViewModel`. The routes are in [specs/contracts/alist-v3.md](specs/contracts/alist-v3.md).

## iCloud sync

```mermaid
flowchart LR
    subgraph tv["Apple TV"]
        TVStores["Progress · Recents · Engine stores"]
        TVSync["WatchHistorySync"]
    end
    subgraph mac["Mac"]
        MacStores["Progress · Recents · Engine stores"]
        MacSync["WatchHistorySync"]
    end
    CK[("CloudKit private database<br/>iCloud.&lt;bundle prefix&gt;")]

    TVStores <--> TVSync
    MacStores <--> MacSync
    TVSync <-- CloudWatchHistoryTransport --> CK
    MacSync <-- CloudWatchHistoryTransport --> CK
```

The same sync code runs on both platforms. Entries are matched by username, file name and size, not by server address. Library folders, scans, exclusions and skip settings stay on each device. TMDB metadata is shared through the AList server instead, see [Shared metadata](#shared-metadata).

## Adding a feature to both apps

1. Put the logic in a model, store or view model under `AListTV/`, so both targets get it. `PlayerCoordinator` is the place for anything playback-related.
2. Build the tvOS interface in `AListTV/Features/...` and the Mac interface in `MarqueeMac/`.
3. When shared code needs a platform API, use `#if canImport(UIKit)` or `#if os(macOS)` around the smallest possible piece, or add an alias or stand-in to `PlatformCompat.swift`.
4. Build both schemes, `AListTV` and `MarqueeMac`. The override workspace in [AGENTS.md](AGENTS.md) builds both without downloading the binary packages.
