# AList tvOS Client Specification

This document is the normative behavior source for the tvOS 17 milestone. The terms MUST, MUST NOT, SHOULD, and MAY are interpreted as RFC 2119 requirements. UI wording is informative; states and transitions are normative.

## Connection and authentication

### TVOS-CONN-001 — Server URL boundary

**Given** a user-provided server address, **when** the client validates it, **then** it MUST accept only an absolute URL whose scheme is exactly `https`, whose host is non-empty, and which contains no user, password, query, or fragment. It MUST remove trailing path slashes while preserving a non-default port and a non-root path prefix. It MUST reject HTTP, relative URLs, missing hosts, and userinfo before making a request.

### TVOS-AUTH-001 — Login request

**Given** a validated base URL and credentials, **when** login is submitted, **then** the client MUST `POST <base-path>/api/auth/login` with JSON fields `username`, `password`, and optional `otp_code`, and MUST send the stable `Client-Id` header.

### TVOS-AUTH-002 — Two-factor challenge

**Given** login returns envelope code 402 or HTTP status 402, **when** the response is handled, **then** the client MUST enter the 2FA input state. The next submission MUST reuse the same username, password, and `Client-Id` and MUST add the entered OTP. Password and OTP exist in memory only until success, cancellation, or view-model release.

### TVOS-AUTH-003 — Credential persistence

**Given** login succeeds, **when** the session is committed, **then** the client MUST save the token to Keychain before saving the normalized base URL, username, and stable UUID `Client-Id` to UserDefaults, and only then enter the connected state. It MUST NOT persist password or OTP. Any persistence failure MUST prevent the connected state.

### TVOS-AUTH-004 — Session recovery and authenticated headers

**Given** an authenticated API call, **when** the request is built, **then** it MUST send the token verbatim in `Authorization` and the same stable `Client-Id`. **Given** a token at launch, **when** recovery runs, **then** the client MUST call `GET /api/me`. A 401 MUST delete the token and return to login. Any other error MUST retain the token and expose a retryable recovery error.

## Browsing

### TVOS-BROWSE-001 — Root listing and stable grouping

**Given** a connected session, **when** the root loads, **then** the client MUST request `/api/fs/list` with path `/`, page 1, `per_page` 200, and `refresh` false. Directories MUST precede files while response order remains unchanged within each group.

### TVOS-BROWSE-002 — Navigation, focus, and states

**Given** a directory item, **when** it is opened, **then** its virtual path MUST be formed with POSIX joining rules. Returning to a parent MUST restore focus to the card that opened the child. Empty, loading, retryable failure, and permission-denied (403) states MUST each provide a focusable UI target. Names containing `/` MUST be rejected rather than interpreted as nested paths.

### TVOS-BROWSE-003 — Pagination and deduplication

**Given** a page reports `has_more == true`, **when** focus approaches the final eight items (or the last item when fewer than eight exist), **then** the next page MUST be requested at most once. If `has_more` is absent, a full page MUST imply another page and a short page MUST end pagination; one final empty request is allowed. Items MUST be deduplicated by `virtual_path`, retaining the first occurrence.

## Playback

### TVOS-PLAY-001 — Fresh secure playable URL

**Given** a non-directory item is selected, **when** playback begins, **then** the client MUST call `/api/fs/get` for its `virtual_path`, validate the returned `raw_url` as an absolute HTTPS URL, and pass it to the playback controller. Empty, relative, or HTTP URLs MUST produce an unplayable state and MUST NOT downgrade to plaintext. Directory objects MUST be rejected without calling `/api/fs/get`. A file with a downloaded copy (TVOS-PLAY-010) plays that copy instead.

### TVOS-PLAY-002 — One-time URL refresh

**Given** the current playback item first reaches a failure state, **when** the failure event is observed, **then** the client MUST call `/api/fs/get` exactly once more, validate and replace the playback item, and seek to the pre-failure position. A second failure in the same play session MUST stop automatic retry and expose the readable underlying error. A new selected object starts a new retry budget.

### TVOS-PLAY-003 — Resume progress

**Given** active playback, **when** ten seconds elapse, playback pauses, or the player exits, **then** position and duration MUST be evaluated for persistence. A finite duration greater than zero and position at least 30 seconds but below 90% MUST be saved and restored on the next play. Progress at or above 90% MUST be deleted. Identity MUST contain the normalized base URL, username, and `virtual_path`; at most the 500 most recently updated records are retained.

### TVOS-PLAY-004 — Ten-second seeking

**Given** seekable playback, **when** the focused playback surface receives a Siri Remote left/right press or the user activates visible rewind/forward controls, **then** position MUST move by exactly minus/plus ten seconds and clamp to zero and known duration. Directional focus movement among controls MUST NOT seek.

While a video is on screen, a swipe on the remote's touch surface MUST be ignored: it MUST NOT seek, move focus, show the controls, or open the folder shelf. The exceptions are a horizontal swipe on the focused progress bar, which scrubs, a horizontal swipe on the open folder shelf, which browses it, and swipes inside an open menu or the failure card, which move focus as usual. Clickpad presses MUST work everywhere, and the thumb's drift during a press MUST NOT count as a swipe.

### TVOS-PLAY-005 — Subtitle selection

**Given** playback with embedded subtitle tracks or supported same-directory subtitle files, **when** the subtitle menu is opened, **then** it MUST offer Off, embedded tracks, and all discovered external files with matching video basenames first. Loading or selecting an external subtitle MUST NOT delay or stop video playback. Errors MUST be non-fatal and preserve the active subtitle.

### TVOS-PLAY-006 — Audio track selection

**Given** playback has multiple embedded audio tracks, **when** the user selects a track, **then** the player MUST switch to it without restarting, pausing, or dismissing playback.

### TVOS-PLAY-007 — Non-sensitive diagnostics

**Given** a playback session, **when** the user enables diagnostics, **then** a toggleable panel MUST show timing, demux, video, and audio/subtitle counters and metadata no more than once per second. The rendered panel MUST NOT contain URLs, hosts, request headers, credentials, cookies, or tokens.

### TVOS-PLAY-008 — Optional same-directory auto-next

**Given** the user has enabled automatic next playback, **when** a video or audio item reaches its natural end, **then** the client MUST fetch the current directory, filter to video and audio items, sort them by filename in ascending natural order, and play the item immediately after the completed item. Directories, subtitle files, and other non-media files MUST be skipped. The client MUST NOT wrap from the last item to the first, MUST keep the player presented during a transition, and MUST ignore stop events caused by replacement, failure recovery, pause, or exit. The preference MUST persist across launches and default to enabled for new installations.

### TVOS-PLAY-009 — Per-video playback engine

**Given** playback of a video, **when** the user opens the player's engine menu, **then** it MUST offer Automatic and each engine this device has: VLC (VLCKit), mpv (MPVKit) and Apple AVPlayer. Automatic MUST play a Dolby Vision stream offered by the server on AVPlayer when the device can decode it, and every other file on mpv (on VLC when the device has no mpv). Choosing an engine MUST reopen the current file on it from the current position and keep the external subtitle selection; the choice MUST persist for that file (keyed like resume progress) across launches, and choosing Automatic MUST forget it. Other files MUST be unaffected. When playback fails, the failure card MUST offer the other engines, and its actions MUST take focus from the transport controls.

### TVOS-PLAY-010 — Downloaded copies (iPhone and iPad)

**Given** the iPhone or iPad app, **when** the user chooses Download on a video (or Download Videos on a folder), **then** the client MUST resolve the file's `raw_url` through `/api/fs/get`, validate it like TVOS-PLAY-001, and download it with a background `URLSession` into Application Support, excluded from backups, together with the subtitle files named after the video. Downloads MUST be kept per account (server URL and username), MUST be pausable and resumable from where they stopped when the server supports ranges, and MUST NOT start when the device has too little free space. **When** a file with a finished copy is played, the player MUST play the local file without calling `/api/fs/get`; if the server can't list the folder, the player MUST offer the downloaded subtitles and queue the downloaded videos of that folder. **When** the session can't be restored because the server is unreachable, the sign-in screen MUST offer the remembered account's downloads, and resume progress MUST be saved under that account. The tvOS and macOS apps keep no downloads.

### TVOS-PLAY-011 — Online subtitles (tvOS)

**Given** playback of any video, opened from Files, Gallery or Top Shelf, **when** the user opens the player's subtitle menu, **then** it MUST offer Find Subtitles Online, also when the video has no subtitles at all. The search MUST start from the title and episode in the video's file and folder names, MUST let the user edit that text, and MUST look only for the languages the user selected; the selection MUST persist across launches and start from the system languages. It MUST use every service that has a key (OpenSubtitles, Assrt), and one service failing MUST NOT hide the other's results. Keys typed in the app MUST be kept in the Keychain and MUST only be sent to their own service's API. When the signed-in AList server offers its own keys (`GET /api/subtitles/services`), the client MUST search through that server without ever receiving them; a key typed on the device takes precedence, and servers without that API MUST be treated as having no keys. Assrt calls MUST stay within its quota (5 a minute, shared by token and internet address): repeated searches MUST NOT be sent again, a call MUST stay free for a download, and when the quota is used up the client MUST wait and continue instead of failing. Assrt's download links MUST NOT be stored, and the services in use MUST be credited with a link to them. **When** a result is chosen, the client MUST download it, check that it holds readable SRT or ASS/SSA cues, show it without stopping playback, and offer and select it again the next time that video plays, for as long as the system keeps the app's caches. The subtitle menu MUST let the user remove each of the video's downloaded files, and the home screen's top bar MUST open a list of every downloaded file on the device with its video and size, where the user can remove one or, after confirming, all of them; subtitle files on the server MUST NOT be touched. Results whose listed size, and downloaded files whose number of lines, are far too small for the video's length MUST be marked as possibly incomplete and listed last, but MUST stay selectable. Errors MUST be non-fatal and preserve the active subtitle.

## Transport security

### TVOS-SEC-001 — System TLS only

**Given** any client request or media URL, **when** TLS trust is evaluated, **then** the client MUST rely only on the system trust chain. The app MUST NOT add self-signed-certificate bypasses, ATS arbitrary-load/local-network exceptions, or certificate pinning.

## Change rule

When this specification conflicts with code, update this file and the acceptance mapping first, then update tests and implementation. A milestone is incomplete unless every requirement has an implementation symbol and test or explicit manual scenario in `traceability.md`.
