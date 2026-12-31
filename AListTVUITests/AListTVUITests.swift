import XCTest

final class AListTVUITests: XCTestCase {
    private var app: XCUIApplication!
    private let remote = XCUIRemote.shared

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        app = XCUIApplication()
        let fixtureUsername = name.contains("OTPChallenge") ? "otp" : "alice"
        app.launchArguments.append(contentsOf: [
            "ui-testing",
            "ui-server=https://alist.example",
            "ui-username=\(fixtureUsername)",
            "ui-password=password",
            "ui-otp=123456"
        ])
        if name.localizedCaseInsensitiveContains("autoplay") {
            app.launchArguments.append("ui-testing-autoplay")
        }
        app.launch()
    }

    func testLoginThenBrowseRoot() {
        login(username: "alice")
        XCTAssertTrue(app.buttons["browser.item./Shows"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["browser.item./Sample.mp4"].exists)
    }

    func testSwitchesBetweenCardAndListViews() {
        login(username: "alice")
        let viewMode = app.buttons["browser.view-mode"]
        XCTAssertTrue(viewMode.waitForExistence(timeout: 3))
        let initialLabel = viewMode.label
        XCTAssertTrue(["List view", "Card view"].contains(initialLabel))

        focusAndSelect(viewMode, direction: .up)

        XCTAssertNotEqual(app.buttons["browser.view-mode"].label, initialLabel)
        XCTAssertTrue(app.buttons["browser.item./Shows"].exists)
    }

    func testSortMenuShowsCriteriaAndDirection() {
        login(username: "alice")
        let sort = app.buttons["browser.sort"]
        XCTAssertTrue(sort.waitForExistence(timeout: 3))

        focusSpatially(sort)
        remote.press(.select)

        XCTAssertTrue(app.buttons["Name"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["Modified date"].exists)
        XCTAssertTrue(app.buttons["Size"].exists)
        XCTAssertTrue(app.buttons["Ascending"].exists || app.buttons["Descending"].exists)
    }

    func testRecentsStartsEmptyAndLeadsToBrowse() {
        login(username: "alice", openBrowse: false)
        showFiles()

        XCTAssertTrue(app.buttons["recents.browse"].waitForExistence(timeout: 3))
        attachScreenshot(named: "recents-empty")
        focusAndSelect(app.buttons["recents.browse"], direction: .down)

        XCTAssertTrue(app.buttons["browser.item./Shows"].waitForExistence(timeout: 3))
    }

    func testOpenedFilesAppearInRecentsNewestFirstAndReplay() {
        login(username: "alice")
        openAndDismissPlayer(app.buttons["browser.item./Sample.mp4"], direction: .right)
        openAndDismissPlayer(app.buttons["browser.item./Next.mp3"], direction: .left)

        focusSpatially(app.buttons["files.mode.recents"])
        remote.press(.select)
        let newest = app.buttons["recents.item./Next.mp3"]
        let older = app.buttons["recents.item./Sample.mp4"]
        XCTAssertTrue(newest.waitForExistence(timeout: 3))
        XCTAssertTrue(older.exists)
        XCTAssertTrue(
            newest.frame.minY < older.frame.minY
                || (newest.frame.minY == older.frame.minY && newest.frame.minX < older.frame.minX),
            "Most recently opened file should come first"
        )
        XCTAssertFalse(app.buttons["recents.item./Shows"].exists)
        focusSpatially(newest)
        attachScreenshot(named: "recents-grid")

        let viewMode = app.buttons["recents.view-mode"]
        let initialLabel = viewMode.label
        focusAndSelect(viewMode, direction: .up)
        XCTAssertNotEqual(app.buttons["recents.view-mode"].label, initialLabel)
        XCTAssertTrue(newest.waitForExistence(timeout: 3))
        attachScreenshot(named: "recents-list")

        focusAndSelect(older, direction: .down)
        XCTAssertTrue(app.buttons["player.done"].waitForExistence(timeout: 3))
    }

    func testGalleryListsUnmatchedVideosUnderUnindexed() {
        login(username: "alice", openBrowse: false)

        // UI tests run without a TMDB key, so nothing has an exact match.
        XCTAssertTrue(app.staticTexts["Un-indexed"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Movies"].exists)
        XCTAssertFalse(app.staticTexts["TV Shows"].exists)
        attachScreenshot(named: "gallery-unindexed")

        focusLibrarySettings()
        remote.press(.select)
        XCTAssertTrue(app.buttons["gallery.settings.update"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["gallery.settings.rescan"].exists)
        XCTAssertTrue(app.buttons["gallery.settings.clean-up"].exists)
        attachScreenshot(named: "gallery-settings")
    }

    func testLongPressExcludesFromGalleryAndSettingsIncludesAgain() {
        login(username: "alice")
        // The fixture has no library folders, so the whole server is the library.
        let folder = app.buttons["browser.item./Shows"]
        focus(folder, direction: .right)
        remote.press(.select, forDuration: 1.5)
        XCTAssertTrue(menuItem("Exclude from Gallery").waitForExistence(timeout: 3))
        XCTAssertTrue(menuItem("Add to Gallery").exists)
        attachScreenshot(named: "browse-folder-menu")
        remote.press(.menu)

        let video = app.buttons["browser.item./Sample.mp4"]
        focus(video, direction: .right)
        remote.press(.select, forDuration: 1.5)
        XCTAssertTrue(menuItem("Exclude from Gallery").waitForExistence(timeout: 3))
        attachScreenshot(named: "browse-video-menu")
        remote.press(.menu)

        focusSpatially(app.buttons["home.mode.gallery"])
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["Un-indexed"].waitForExistence(timeout: 5))
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'gallery.title.' AND hasFocus == true")).firstMatch
        for _ in 0..<6 where !card.exists {
            remote.press(.down)
            Thread.sleep(forTimeInterval: 0.3)
        }
        XCTAssertTrue(card.exists, "Focus should reach a Gallery card")
        // Step to the show whose episodes share the Shows folder.
        let showCard = app.buttons["gallery.title.Shows"]
        if showCard.exists { focusSpatially(showCard) }
        remote.press(.select, forDuration: 1.5)
        let excludeFolder = menuItem("Exclude Folder “Shows”")
        XCTAssertTrue(excludeFolder.waitForExistence(timeout: 3), app.debugDescription)
        attachScreenshot(named: "gallery-card-menu")
        for _ in 0..<12 where !excludeFolder.hasFocus {
            remote.press(.down)
            Thread.sleep(forTimeInterval: 0.2)
        }
        remote.press(.select)

        // The fixture's only Gallery videos are in Shows, so the empty state's button opens settings.
        let settings = app.buttons["Library Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        focusSpatially(settings)
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["EXCLUDED"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["/Shows"].exists)
        attachScreenshot(named: "gallery-settings-excluded")
    }

    func testMarkThisAndEarlierAsWatchedAsksFirst() {
        login(username: "alice", openBrowse: false)
        XCTAssertTrue(app.staticTexts["Un-indexed"].waitForExistence(timeout: 5))
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'gallery.title.' AND hasFocus == true")).firstMatch
        for _ in 0..<6 where !card.exists {
            remote.press(.down)
            Thread.sleep(forTimeInterval: 0.3)
        }
        focusSpatially(app.buttons["gallery.title.Shows"])
        remote.press(.select)

        // Episodes load lazily, so use one that is on screen from the start.
        let episode = app.buttons["gallery.detail.episode.1.4"]
        XCTAssertTrue(episode.waitForExistence(timeout: 5))
        focusSpatially(episode)
        let isWatched = { (number: Int) in
            (self.app.buttons["gallery.detail.episode.1.\(number)"].value as? String)?.contains("Watched") == true
        }
        XCTAssertFalse(isWatched(1))

        // Menu order: Mark as Watched, Mark This and Earlier as Watched, Show in Browse.
        let openMarkEarlier = {
            self.remote.press(.select, forDuration: 1.5)
            XCTAssertTrue(self.menuItem("Mark This and Earlier as Watched").waitForExistence(timeout: 3))
            self.remote.press(.down)
            Thread.sleep(forTimeInterval: 0.3)
            self.remote.press(.select)
        }
        openMarkEarlier()
        XCTAssertTrue(app.sheets["Mark 4 Episodes as Watched?"].waitForExistence(timeout: 3), app.debugDescription)
        attachScreenshot(named: "gallery-mark-earlier-confirm")

        // Backing out changes nothing.
        remote.press(.menu)
        Thread.sleep(forTimeInterval: 2)
        attachScreenshot(named: "gallery-mark-earlier-cancelled")
        XCTAssertTrue(episode.hasFocus, "Focus should return to the episode")
        XCTAssertFalse(app.sheets["Mark 4 Episodes as Watched?"].exists)
        XCTAssertTrue(episode.exists)
        XCTAssertFalse((1...4).contains(where: isWatched))

        openMarkEarlier()
        XCTAssertTrue(app.sheets["Mark 4 Episodes as Watched?"].waitForExistence(timeout: 3))
        let confirm = app.buttons.matching(NSPredicate(format: "label == %@ AND hasFocus == true", "Mark as Watched")).firstMatch
        for _ in 0..<3 where !confirm.exists {
            remote.press(.up)
            Thread.sleep(forTimeInterval: 0.3)
        }
        XCTAssertTrue(confirm.exists)
        remote.press(.select)

        let watched = NSPredicate { _, _ in (1...4).allSatisfy(isWatched) }
        wait(for: [expectation(for: watched, evaluatedWith: nil)], timeout: 3)
        XCTAssertFalse(isWatched(5))
        attachScreenshot(named: "gallery-mark-earlier-done")

        // Nothing earlier is left, so the menu no longer offers it.
        remote.press(.select, forDuration: 1.5)
        XCTAssertTrue(menuItem("Mark as Unwatched").waitForExistence(timeout: 3))
        XCTAssertFalse(menuItem("Mark This and Earlier as Watched").exists)
        remote.press(.menu)
    }

    /// tvOS exposes context menu actions as plain elements, not buttons.
    private func menuItem(_ label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    func testModeSwitchKeepsBrowseFolder() {
        login(username: "alice")
        focusAndSelect(app.buttons["browser.item./Shows"], direction: .right)
        XCTAssertTrue(app.buttons["browser.item./Shows/Episode.mp4"].waitForExistence(timeout: 3))

        focusAndSelect(app.buttons["files.mode.recents"], direction: .up)
        XCTAssertTrue(app.buttons["recents.browse"].waitForExistence(timeout: 3))
        focusAndSelect(app.buttons["files.mode.browse"], direction: .right)

        XCTAssertTrue(app.buttons["browser.item./Shows/Episode.mp4"].waitForExistence(timeout: 3))
        attachScreenshot(named: "browse-nested")

        // Menu climbs out of the folder first, then hands focus to the Files
        // switcher, then to the top bar.
        remote.press(.menu)
        let shows = app.buttons["browser.item./Shows"]
        XCTAssertTrue(shows.waitForExistence(timeout: 3))
        focus(shows, direction: .down)
        remote.press(.menu)
        waitForFocus(app.buttons["files.mode.browse"])
        remote.press(.menu)
        waitForFocus(app.buttons["home.mode.files"])
    }

    func testMenuFromFilesTabsReturnsToTopBar() {
        login(username: "alice", openBrowse: false)
        showFiles()
        let recentsTab = app.buttons["files.mode.recents"]
        // Down from the top bar lands on the selected tab, not the nearest one.
        remote.press(.down)
        waitForFocus(recentsTab)

        // Menu on the tabs hands focus back to Files in the top bar.
        remote.press(.menu)
        waitForFocus(app.buttons["home.mode.files"])
    }

    func testUpFromFilesTabsLandsOnFilesInTopBar() {
        login(username: "alice", openBrowse: false)
        showFiles()
        let recentsTab = app.buttons["files.mode.recents"]
        let browseTab = app.buttons["files.mode.browse"]
        let filesMode = app.buttons["home.mode.files"]
        remote.press(.down)
        waitForFocus(recentsTab)

        // Up lands on the selected mode, not on the buttons at the far right.
        remote.press(.up)
        waitForFocus(filesMode)

        remote.press(.down)
        waitForFocus(recentsTab)
        remote.press(.right)
        waitForFocus(browseTab)
        remote.press(.up)
        waitForFocus(filesMode)

        // Left and Right still reach everything else in the top bar.
        remote.press(.right)
        waitForFocus(app.buttons["home.subtitles"])
        remote.press(.right)
        waitForFocus(app.buttons["browser.logout"])
        remote.press(.left)
        waitForFocus(app.buttons["home.subtitles"])
        remote.press(.left)
        waitForFocus(filesMode)
        remote.press(.left)
        waitForFocus(app.buttons["home.mode.gallery"])
    }

    func testUpFromGalleryLandsOnGalleryInTopBar() {
        login(username: "alice", openBrowse: false)
        XCTAssertTrue(app.staticTexts["Un-indexed"].waitForExistence(timeout: 5))
        let galleryMode = app.buttons["home.mode.gallery"]
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'gallery.title.' AND hasFocus == true")).firstMatch
        for _ in 0..<4 where !card.exists {
            remote.press(.down)
            Thread.sleep(forTimeInterval: 0.3)
        }
        XCTAssertTrue(card.exists, "Focus should reach a Gallery card")
        remote.press(.up)
        waitForFocus(galleryMode)

        // The library buttons sit right below Downloaded Subtitles and Sign
        // Out, yet Up still lands on the selected mode.
        focusLibrarySettings()
        remote.press(.up)
        waitForFocus(galleryMode)

        // Coming back from the right stops at every button on the way.
        remote.press(.right)
        waitForFocus(app.buttons["home.mode.files"])
        remote.press(.right)
        waitForFocus(app.buttons["home.subtitles"])
        remote.press(.left)
        waitForFocus(app.buttons["home.mode.files"])
        remote.press(.left)
        waitForFocus(galleryMode)
    }

    func testOTPChallengeThenLogin() {
        loginForm(username: "otp")
        focusAndSelect(app.buttons["connection.connect"], direction: .down)
        let otp = app.textFields["connection.otp"]
        XCTAssertTrue(otp.waitForExistence(timeout: 3))
        XCTAssertEqual(otp.value as? String, "123456")
        let verify = app.buttons["connection.verify"]
        if !verify.hasFocus { remote.press(.down) }
        if !verify.hasFocus { remote.press(.right) }
        XCTAssertTrue(verify.hasFocus)
        remote.press(.select)
        assertLandsOnGallery()
    }

    func testLogoutReturnsToConnection() {
        login(username: "alice")
        let logout = app.buttons["browser.logout"]
        XCTAssertTrue(logout.waitForExistence(timeout: 3))
        focusAndSelect(logout, direction: .up)
        let server = app.textFields["connection.server"]
        XCTAssertTrue(server.waitForExistence(timeout: 3))
        XCTAssertEqual(server.value as? String, "https://alist.example")
        XCTAssertEqual(app.textFields["connection.username"].value as? String, "alice")
        XCTAssertEqual(app.secureTextFields["connection.password"].value as? String, "Password")
        XCTAssertFalse(app.buttons["browser.item./Shows"].exists)
    }

    func testOpenVideoThenReturnRestoresFocus() {
        login(username: "alice")
        let video = app.buttons["browser.item./Sample.mp4"]
        XCTAssertTrue(video.waitForExistence(timeout: 3))
        focusAndSelect(video, direction: .right)
        let done = app.buttons["player.done"]
        XCTAssertTrue(done.waitForExistence(timeout: 3))
        remote.press(.menu)
        XCTAssertFalse(done.waitForExistence(timeout: 1))

        remote.press(.up)
        XCTAssertTrue(done.waitForExistence(timeout: 3))
        remote.press(.menu)
        XCTAssertFalse(done.waitForExistence(timeout: 1))

        remote.press(.menu)
        XCTAssertTrue(video.waitForExistence(timeout: 3))
        expectation(for: NSPredicate(format: "value == 'focused'"), evaluatedWith: video)
        waitForExpectations(timeout: 3)
    }

    func testAutoplayNextMediaCanBeDisabled() {
        login(username: "alice")
        let video = app.buttons["browser.item./Next.mp3"]
        XCTAssertTrue(video.waitForExistence(timeout: 3))
        focusAndSelect(video, direction: .right)

        let toggle = app.buttons["player.autoplay-toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 3))
        if toggle.value as? String == "Off" {
            focusAndSelect(toggle, direction: .right)
            XCTAssertEqual(toggle.value as? String, "On")
        }
        focusAndSelect(toggle, direction: .right)
        XCTAssertTrue((toggle.value as? String)?.hasPrefix("Off") == true)
        XCTAssertTrue((toggle.value as? String)?.contains("OFF") == true)
        let feedbackHidden = expectation(for: NSPredicate(format: "value == 'Off'"), evaluatedWith: toggle)
        wait(for: [feedbackHidden], timeout: 1.5)

        let title = app.staticTexts["player.now-playing-title"]
        XCTAssertEqual(title.label, "Next.mp3")

        remote.press(.select)
        XCTAssertTrue((toggle.value as? String)?.hasPrefix("On") == true)
        XCTAssertTrue((toggle.value as? String)?.contains("ON") == true)

        Thread.sleep(forTimeInterval: 1.5)
    }

    func testAutoplayNextMediaAdvancesInTheSamePlayer() {
        login(username: "alice")
        let video = app.buttons["browser.item./Next.mp3"]
        XCTAssertTrue(video.waitForExistence(timeout: 3))
        focusAndSelect(video, direction: .right)

        let nextTitle = app.staticTexts["Sample.mp4"]
        XCTAssertTrue(nextTitle.waitForExistence(timeout: 7))
        XCTAssertTrue(app.buttons["player.done"].exists)
    }

    func testCoverFlowSwitchesMediaInTheSameFolderWithoutLeavingPlayer() {
        login(username: "alice")
        focusAndSelect(app.buttons["browser.item./Shows"], direction: .right)
        let episode = app.buttons["browser.item./Shows/S01E03 Northern Lights.mkv"]
        XCTAssertTrue(episode.waitForExistence(timeout: 3))
        focusSpatially(episode)
        remote.press(.select)

        let title = app.staticTexts["player.now-playing-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 3))
        XCTAssertEqual(title.label, "S01E03 Northern Lights.mkv")
        waitForPlaybackLabel("Pause", element: app.buttons["player.play-pause"])

        // Down from the transport row opens the shelf on the playing item; only
        // media files from the folder are listed (no subtitles or notes).
        remote.press(.down)
        let coverFlow = app.buttons["player.cover-flow"]
        XCTAssertTrue(coverFlow.waitForExistence(timeout: 3))
        waitForValue("5 of 12", element: coverFlow)
        XCTAssertEqual(coverFlow.label, "S01E03 Northern Lights.mkv")
        attachScreenshot(named: "cover-flow-open")

        remote.press(.right)
        remote.press(.right)
        waitForValue("7 of 12", element: coverFlow)
        XCTAssertEqual(coverFlow.label, "S01E05 Paper Moon.mkv")
        attachScreenshot(named: "cover-flow-browsed")

        remote.press(.select)
        XCTAssertFalse(coverFlow.waitForExistence(timeout: 1))
        let switched = expectation(for: NSPredicate(format: "label == 'S01E05 Paper Moon.mkv'"), evaluatedWith: title)
        wait(for: [switched], timeout: 3)

        // Menu dismisses the shelf but keeps the player open.
        remote.press(.down)
        XCTAssertTrue(coverFlow.waitForExistence(timeout: 3))
        waitForValue("7 of 12", element: coverFlow)
        remote.press(.left)
        waitForValue("6 of 12", element: coverFlow)
        attachScreenshot(named: "cover-flow-reopened")
        remote.press(.menu)
        XCTAssertFalse(coverFlow.waitForExistence(timeout: 1))
        remote.press(.up)
        XCTAssertTrue(app.buttons["player.done"].waitForExistence(timeout: 3))
        XCTAssertEqual(title.label, "S01E05 Paper Moon.mkv")
    }

    func testVisibleSeekButtonsMoveExactlyTenSeconds() {
        openFixturePlayer()
        let playPause = app.buttons["player.play-pause"]
        XCTAssertTrue(playPause.waitForExistence(timeout: 3))
        let currentTime = app.staticTexts["player.current-time"]
        let rewind = app.buttons["player.seek-backward-10"]
        let forward = app.buttons["player.seek-forward-10"]
        let progress = app.descendants(matching: .any)["player.progress"]
        XCTAssertTrue(progress.waitForExistence(timeout: 3))
        XCTAssertGreaterThanOrEqual(progress.frame.width, 500)
        XCTAssertTrue(currentTime.exists)
        XCTAssertTrue(playPause.exists)
        focus(rewind, direction: .left)
        remote.press(.select)
        XCTAssertEqual(currentTime.label, "00:35")
        focus(forward, direction: .right)
        remote.press(.select)
        XCTAssertEqual(currentTime.label, "00:45")
    }

    func testPlayingControlsAutoHideAfterRemoteInactivity() {
        openFixturePlayer()
        let playPause = app.buttons["player.play-pause"]
        XCTAssertTrue(playPause.waitForExistence(timeout: 3))

        remote.press(.up)
        let hidden = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: playPause)
        wait(for: [hidden], timeout: 3.75)

        remote.press(.playPause)
        XCTAssertTrue(playPause.waitForExistence(timeout: 1))
    }

    func testResumePromptAndRemotePlaybackToggles() {
        openFixturePlayer()
        remote.press(.menu)
        remote.press(.menu)

        let video = app.buttons["browser.item./Sample.mp4"]
        XCTAssertTrue(video.waitForExistence(timeout: 3))
        focusAndSelect(video, direction: .right)

        let prompt = app.descendants(matching: .any)["player.resume-prompt"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '00:00:45'")).firstMatch.exists)
        XCTAssertTrue(app.buttons["player.resume"].exists)

        focusAndSelect(app.buttons["player.resume"], direction: .up)
        let playPause = app.buttons["player.play-pause"]
        XCTAssertTrue(playPause.waitForExistence(timeout: 3))
        waitForPlaybackLabel("Pause", element: playPause)

        remote.press(.playPause)
        waitForPlaybackLabel("Play", element: playPause)
        remote.press(.playPause)
        waitForPlaybackLabel("Pause", element: playPause)
    }

    func testResumePromptKeepsStartOverFocusedThroughCountdown() {
        openFixturePlayer()
        remote.press(.menu)
        remote.press(.menu)

        let video = app.buttons["browser.item./Sample.mp4"]
        XCTAssertTrue(video.waitForExistence(timeout: 3))
        focusAndSelect(video, direction: .right)

        let prompt = app.descendants(matching: .any)["player.resume-prompt"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 3))
        let startOver = app.buttons["player.start-over"]
        focus(startOver, direction: .right)

        // The countdown ticks every second; each tick used to pull focus back
        // to Continue.
        Thread.sleep(forTimeInterval: 2.5)
        XCTAssertTrue(prompt.exists)
        XCTAssertTrue(startOver.hasFocus, app.debugDescription)
    }

    func testSubtitleSelectionJourney() {
        openFixturePlayer()
        let subtitles = app.buttons["player.subtitles"]
        let playPause = app.buttons["player.play-pause"]
        XCTAssertTrue(subtitles.waitForExistence(timeout: 3))
        XCTAssertTrue(playPause.waitForExistence(timeout: 3))
        XCTAssertTrue(playPause.exists)

        // Navigate to subtitles button and open dialog
        focus(subtitles, direction: .right)
        remote.press(.select)

        // Verify all options exist
        XCTAssertTrue(dialogButton(containing: "Off").waitForExistence(timeout: 3))
        XCTAssertTrue(dialogButton(containing: "English · en · WebVTT").exists, "Embedded subtitle should exist")
        XCTAssertTrue(dialogButton(containing: "Sample.zh.srt").exists, "External subtitle Sample.zh.srt should exist")
        XCTAssertTrue(dialogButton(containing: "Unrelated.ass").exists, "External subtitle Unrelated.ass should exist")

        // Select Off
        let offBtn = dialogButton(containing: "Off")
        focus(offBtn, direction: .up)
        remote.press(.select)

        // Reopen dialog and verify Off is selected
        waitForFocus(subtitles)
        remote.press(.select)
        XCTAssertTrue(dialogButton(containing: "Off").waitForExistence(timeout: 3))
        assertDialogSelection("Off", file: #file, line: #line)

        // Select embedded English
        let embeddedBtn = dialogButton(containing: "English · en · WebVTT")
        focus(embeddedBtn, direction: .down)
        remote.press(.select)

        // Reopen dialog and verify English is selected
        waitForFocus(subtitles)
        remote.press(.select)
        XCTAssertTrue(dialogButton(containing: "English · en · WebVTT").waitForExistence(timeout: 3))
        assertDialogSelection("English · en · WebVTT", file: #file, line: #line)

        // Select Sample.zh.srt
        let sampleBtn = dialogButton(containing: "Sample.zh.srt")
        focus(sampleBtn, direction: .down)
        remote.press(.select)
        sleep(1)

        // Reopen dialog and verify Sample.zh.srt is selected
        waitForFocus(subtitles)
        remote.press(.select)
        XCTAssertTrue(dialogButton(containing: "Sample.zh.srt").waitForExistence(timeout: 3))
        assertDialogSelection("Sample.zh.srt", file: #file, line: #line)

        // Select Unrelated.ass
        let unrelatedBtn = dialogButton(containing: "Unrelated.ass")
        focus(unrelatedBtn, direction: .down)
        remote.press(.select)
        sleep(1)

        // Reopen dialog and verify Unrelated.ass is selected
        waitForFocus(subtitles)
        remote.press(.select)
        XCTAssertTrue(dialogButton(containing: "Unrelated.ass").waitForExistence(timeout: 3))
        assertDialogSelection("Unrelated.ass", file: #file, line: #line)
    }

    func testFindSubtitlesOnlineJourney() {
        openFixturePlayer()
        focusAndSelect(app.buttons["player.subtitles"], direction: .right)
        let find = app.buttons["player.find-subtitles"]
        XCTAssertTrue(find.waitForExistence(timeout: 3))
        focusAndSelect(find, direction: .up)

        // Opening the panel searches for the video straight away.
        let results = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'player.online-subtitles.result.'"))
        XCTAssertTrue(results.firstMatch.waitForExistence(timeout: 3), app.debugDescription)
        waitForFocus(app.buttons["player.online-subtitles.search"])
        attachScreenshot(named: "find-subtitles")

        // Another language adds its results once the page closes.
        let languages = app.buttons["player.online-subtitles.languages"]
        focusSpatially(languages)
        remote.press(.select)
        let japanese = app.buttons["player.online-subtitles.language.ja"]
        XCTAssertTrue(japanese.waitForExistence(timeout: 3))
        let wasSelected = japanese.value as? String == "selected"
        focus(japanese, direction: .down)
        if !wasSelected { remote.press(.select) }
        XCTAssertEqual(japanese.value as? String, "selected")
        attachScreenshot(named: "subtitle-languages")
        remote.press(.menu)
        waitForFocus(languages)
        XCTAssertTrue((languages.value as? String ?? "").contains("Japanese"))

        // The keyboard survives playback ticks, and Menu only closes it.
        let query = app.textFields["player.online-subtitles.query"]
        focusSpatially(query)
        remote.press(.select)
        sleep(4)
        attachScreenshot(named: "subtitle-keyboard")
        remote.press(.menu)
        waitForFocus(query)

        let result = results.matching(NSPredicate(format: "label CONTAINS '.ja.srt'")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 3))
        focus(result, direction: .down)
        remote.press(.select)

        // Back on the Subtitles panel, with the download selected and shown.
        let offset = app.descendants(matching: .any)["player.subtitle-offset"]
        XCTAssertTrue(offset.waitForExistence(timeout: 3), app.debugDescription)
        assertDialogSelection(".ja.srt", file: #file, line: #line)
        attachScreenshot(named: "subtitle-downloaded")
    }

    func testManageDownloadedSubtitlesJourney() {
        openFixturePlayer()
        let removeButtons = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'player.remove-subtitle.'"))

        // Removing the showing file in the player falls back to the one
        // stored next to the video.
        focusAndSelect(app.buttons["player.subtitles"], direction: .right)
        downloadSubtitle("en")
        XCTAssertEqual(removeButtons.count, 1, "only downloaded files can be removed")
        focusSpatially(removeButtons.firstMatch)
        attachScreenshot(named: "subtitle-remove-in-player")
        remote.press(.select)
        XCTAssertTrue(removeButtons.firstMatch.waitForNonExistence(timeout: 3))
        assertDialogSelection("Sample.zh.srt", file: #file, line: #line)

        // The home screen lists what is left on the device.
        downloadSubtitle("en")
        leavePlayerFromSubtitlesPanel()
        waitForFocus(app.buttons["browser.item./Sample.mp4"])
        focusSpatially(app.buttons["home.subtitles"].waited())
        remote.press(.select)
        let item = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'subtitles.item.'")).firstMatch.waited()
        XCTAssertTrue((item.value as? String ?? "").contains("For Sample.mp4"))
        attachScreenshot(named: "downloaded-subtitles")
        focusSpatially(app.buttons["subtitles.remove-all"])
        remote.press(.select)
        let confirm = app.buttons.matching(NSPredicate(format: "label == 'Remove All' AND identifier != 'subtitles.remove-all'")).firstMatch.waited()
        attachScreenshot(named: "downloaded-subtitles-confirm")
        focus(confirm, direction: .up)
        remote.press(.select)
        XCTAssertTrue(item.waitForNonExistence(timeout: 3))
        XCTAssertEqual(app.staticTexts["subtitles.summary"].label, "None on this device")
        attachScreenshot(named: "downloaded-subtitles-empty")
    }

    /// Removing the focused row makes tvOS forget what was focused under the
    /// player, so the app has to put focus back itself.
    func testRemovingSubtitleInPlayerStillReturnsToTheRecentsEntry() {
        login(username: "alice")
        openAndDismissPlayer(app.buttons["browser.item./Sample.mp4"], direction: .right)
        focusSpatially(app.buttons["files.mode.recents"])
        remote.press(.select)
        let entry = app.buttons["recents.item./Sample.mp4"].waited()
        focusSpatially(entry)
        remote.press(.select)
        XCTAssertTrue(app.buttons["player.resume"].waitForExistence(timeout: 3))
        remote.press(.select)
        revealTransport()

        focusAndSelect(app.buttons["player.subtitles"], direction: .right)
        downloadSubtitle("en")
        let removeButton = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'player.remove-subtitle.'")).firstMatch
        focusSpatially(removeButton)
        remote.press(.select)
        XCTAssertTrue(removeButton.waitForNonExistence(timeout: 3))

        leavePlayerFromSubtitlesPanel()
        waitForFocus(entry)
    }

    func testFindSubtitlesOnlineFromGallery() {
        login(username: "alice", openBrowse: false)
        XCTAssertTrue(app.staticTexts["Un-indexed"].waitForExistence(timeout: 5))
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'gallery.title.' AND hasFocus == true")).firstMatch
        for _ in 0..<6 where !card.exists {
            remote.press(.down)
            Thread.sleep(forTimeInterval: 0.3)
        }
        focusSpatially(app.buttons["gallery.title.Shows"])
        remote.press(.select)
        let episode = app.buttons["gallery.detail.episode.1.4"]
        XCTAssertTrue(episode.waitForExistence(timeout: 5))
        focusSpatially(episode)
        remote.press(.select)

        focusAndSelect(app.buttons["player.subtitles"].waited(), direction: .right)
        focusAndSelect(app.buttons["player.find-subtitles"].waited(), direction: .up)
        // The episode being played is what gets searched for.
        XCTAssertEqual(app.textFields["player.online-subtitles.query"].waited().value as? String, "Shows S01E04")
        let result = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'player.online-subtitles.result.'")).firstMatch.waited()
        waitForFocus(app.buttons["player.online-subtitles.search"])
        focus(result, direction: .down)
        remote.press(.select)
        XCTAssertTrue(app.descendants(matching: .any)["player.subtitle-offset"].waitForExistence(timeout: 3))
        assertDialogSelection("Shows.online.", file: #file, line: #line)
        XCTAssertTrue(app.staticTexts["Downloaded subtitle"].exists, "the subtitle shows at once")
        attachScreenshot(named: "gallery-subtitle-downloaded")
    }

    func testSubtitleServiceKeyJourney() {
        openFixturePlayer()
        focusAndSelect(app.buttons["player.subtitles"], direction: .right)
        focusAndSelect(app.buttons["player.find-subtitles"], direction: .up)
        waitForFocus(app.buttons["player.online-subtitles.search"])
        focusSpatially(app.buttons["player.online-subtitles.services"])
        remote.press(.select)
        XCTAssertTrue(app.staticTexts["Assrt"].waitForExistence(timeout: 3))
        attachScreenshot(named: "subtitle-services")
        // Menu steps back one page at a time.
        remote.press(.menu)
        waitForFocus(app.buttons["player.online-subtitles.services"])
        remote.press(.menu)
        waitForFocus(app.buttons["player.find-subtitles"])
    }

    func testSubtitleAppearanceJourney() {
        openFixturePlayer()
        let subtitles = app.buttons["player.subtitles"]
        focusAndSelect(subtitles, direction: .right)

        let appearance = app.buttons["player.subtitle-appearance"]
        XCTAssertTrue(appearance.waitForExistence(timeout: 3))
        focusAndSelect(appearance, direction: .up)

        let panel = app.descendants(matching: .any)["player.subtitle-appearance-panel"]
        XCTAssertTrue(panel.waitForExistence(timeout: 3))

        // Choices are laid out as horizontal rows of chips.
        let serif = app.buttons["player.subtitle-font.serif"]
        focusSpatially(serif)
        remote.press(.select)
        XCTAssertEqual(serif.value as? String, "selected")

        let yellow = app.buttons["player.subtitle-color.yellow"]
        focusSpatially(yellow)
        remote.press(.select)
        XCTAssertEqual(yellow.value as? String, "selected")

        let medium = app.buttons["player.subtitle-opacity.50"]
        focusSpatially(medium)
        remote.press(.select)
        XCTAssertEqual(medium.value as? String, "selected")
    }

    func testAudioSelectionJourney() {
        openFixturePlayer()
        let audio = app.buttons["player.audio"]
        let playPause = app.buttons["player.play-pause"]
        XCTAssertTrue(audio.waitForExistence(timeout: 3))
        XCTAssertTrue(playPause.waitForExistence(timeout: 3))
        XCTAssertTrue(playPause.exists)

        // Navigate to audio button and open dialog
        focus(audio, direction: .right)
        remote.press(.select)

        // Verify both tracks exist
        XCTAssertTrue(dialogButton(containing: "English · en · AAC").waitForExistence(timeout: 3))
        XCTAssertTrue(dialogButton(containing: "Chinese · zh · AAC").exists)

        // Select English (should already be selected)
        let englishBtn = dialogButton(containing: "English · en · AAC")
        focus(englishBtn, direction: .up)
        remote.press(.select)

        // Reopen dialog and verify English is selected
        waitForFocus(audio)
        remote.press(.select)
        XCTAssertTrue(dialogButton(containing: "English · en · AAC").waitForExistence(timeout: 3))
        assertDialogSelection("English · en · AAC", file: #file, line: #line)

        // Move to Chinese and select
        let chineseBtn = dialogButton(containing: "Chinese · zh · AAC")
        focus(chineseBtn, direction: .down)
        remote.press(.select)

        // Reopen dialog and verify Chinese is selected
        waitForFocus(audio)
        remote.press(.select)
        XCTAssertTrue(dialogButton(containing: "Chinese · zh · AAC").waitForExistence(timeout: 3))
        assertDialogSelection("Chinese · zh · AAC", file: #file, line: #line)
    }

    private func dialogButton(containing text: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    private func assertDialogSelection(_ expectedText: String, file: StaticString, line: UInt) {
        let selected = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '✓'")).allElementsBoundByIndex
        let selectedLabels = selected.filter { $0.exists }.map(\.label)
        XCTAssertTrue(
            selectedLabels.count == 1 && selectedLabels.contains(where: { $0.contains(expectedText) }),
            "Expected only '\(expectedText)' to be selected (✓), but selected items are: \(selectedLabels)",
            file: file, line: line
        )
    }
    func testSkipOpeningAndEndingJourney() {
        openFixturePlayer()
        let skip = app.buttons["player.skip-segments"]
        if !skip.waitForExistence(timeout: 1) { remote.press(.up) }
        XCTAssertTrue(skip.waitForExistence(timeout: 3))
        focus(skip, direction: .right)
        remote.press(.select)

        let panel = app.descendants(matching: .any)["player.skip-panel"]
        XCTAssertTrue(panel.waitForExistence(timeout: 3))
        let opening = app.descendants(matching: .any)["player.skip-opening"]
        let ending = app.descendants(matching: .any)["player.skip-ending"]
        XCTAssertEqual(opening.value as? String, "Off")
        XCTAssertEqual(ending.value as? String, "Off")

        // The fixture sits at 0:45 of 2:00.
        let markOpening = app.buttons["player.skip-opening.mark"]
        waitForFocus(markOpening)
        remote.press(.select)
        XCTAssertEqual(opening.value as? String, "Skip first 00:45")

        let longer = app.buttons["player.skip-opening.longer-10"]
        focusSpatially(longer)
        remote.press(.select)
        XCTAssertEqual(opening.value as? String, "Skip first 00:55")

        let markEnding = app.buttons["player.skip-ending.mark"]
        focusSpatially(markEnding)
        remote.press(.select)
        XCTAssertEqual(ending.value as? String, "Skip last 01:15")
        attachScreenshot(named: "skip-panel")

        // Quick presses must add up rather than repeat one step.
        let endingLonger = app.buttons["player.skip-ending.longer-1"]
        focusSpatially(endingLonger)
        remote.press(.select)
        remote.press(.select)
        remote.press(.select)
        XCTAssertEqual(ending.value as? String, "Skip last 01:18")

        remote.press(.menu)
        let closed = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: panel)
        wait(for: [closed], timeout: 3)
    }

    func testDiagnosticsToggleJourney() {
        openFixturePlayer()
        let toggle = app.buttons["player.diagnostics-toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 3))

        focus(toggle, direction: .right)
        remote.press(.select)

        let panel = app.descendants(matching: .any)["player.diagnostics"]
        XCTAssertTrue(panel.waitForExistence(timeout: 3))

        let diagnosticsTree = panel.debugDescription
        XCTAssertTrue(diagnosticsTree.contains("VLC (VLCKit)"), "The playing engine should be visible")
        XCTAssertTrue(diagnosticsTree.contains("1920×1080") || diagnosticsTree.contains("1920\u{00d7}1080"), "Resolution should be visible")
        XCTAssertTrue(diagnosticsTree.contains("H.264"), "Video codec should be visible")
        XCTAssertTrue(diagnosticsTree.contains("AAC"), "Audio codec should be visible")
        XCTAssertTrue(diagnosticsTree.contains("English"), "English audio metadata should be visible")
        for sensitiveValue in ["http://", "https://", "?", "token", "cookie", "header", "media.example"] {
            XCTAssertFalse(diagnosticsTree.localizedCaseInsensitiveContains(sensitiveValue), "Sensitive value leaked: \(sensitiveValue)")
        }

        // The fixture ticks once a second, so the charts gain points.
        let bitrateChart = panel.descendants(matching: .any)["player.diagnostics.bitrate-chart"]
        let framesChart = panel.descendants(matching: .any)["player.diagnostics.frames-chart"]
        XCTAssertTrue(bitrateChart.waitForExistence(timeout: 3), "The bitrate chart should be visible")
        XCTAssertTrue(framesChart.exists, "The frames chart should be visible")
        // About 24 fps; timer jitter moves the decimal.
        let framesValue = NSPredicate(format: "value CONTAINS 'Shown 2'")
        wait(for: [expectation(for: framesValue, evaluatedWith: framesChart)], timeout: 5)
        sleep(4)
        attachScreenshot(named: "diagnostics-charts")

        // Toggle off
        remote.press(.select)
        XCTAssertFalse(panel.exists)
    }

    private func openFixturePlayer() {
        login(username: "alice")
        let video = app.buttons["browser.item./Sample.mp4"]
        XCTAssertTrue(video.waitForExistence(timeout: 3))
        focusAndSelect(video, direction: .right)
        XCTAssertTrue(app.buttons["player.seek-backward-10"].waitForExistence(timeout: 3))
        revealTransport()
    }

    /// The controls hide after three seconds of playback, and a Down press on
    /// the bare video opens the folder shelf, so look before pressing.
    private func revealTransport() {
        let playPause = app.buttons["player.play-pause"]
        for _ in 0..<5 {
            if app.buttons["player.cover-flow"].exists {
                remote.press(.menu)
            } else if playPause.exists, playPause.hasFocus {
                return
            } else {
                remote.press(playPause.exists ? .down : .up)
            }
            Thread.sleep(forTimeInterval: 0.4)
        }
        XCTAssertTrue(playPause.exists, "The transport controls should be showing")
    }

    /// Downloads a subtitle from the open Subtitles panel, which then shows it.
    private func downloadSubtitle(_ language: String) {
        focusAndSelect(app.buttons["player.find-subtitles"].waited(), direction: .up)
        waitForFocus(app.buttons["player.online-subtitles.search"])
        let result = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'player.online-subtitles.result.' AND label CONTAINS %@", ".\(language).")).firstMatch.waited()
        focus(result, direction: .down)
        remote.press(.select)
        XCTAssertTrue(app.descendants(matching: .any)["player.subtitle-offset"].waitForExistence(timeout: 3))
    }

    /// Menu closes the Subtitles panel along with the controls, and a second
    /// press closes the player. A third would already leave the file behind.
    private func leavePlayerFromSubtitlesPanel() {
        remote.press(.menu)
        XCTAssertTrue(app.buttons["player.find-subtitles"].waitForNonExistence(timeout: 3))
        remote.press(.menu)
    }

    /// Signs in, checks the app lands on Gallery, then opens Files › Browse
    /// unless the test wants to stay on the landing screen.
    private func login(username: String, openBrowse: Bool = true) {
        loginForm(username: username)
        focusAndSelect(app.buttons["connection.connect"], direction: .down)
        assertLandsOnGallery()
        if openBrowse { showBrowse() }
    }

    private func assertLandsOnGallery() {
        let galleryTab = app.buttons["home.mode.gallery"]
        XCTAssertTrue(galleryTab.waitForExistence(timeout: 3))
        XCTAssertTrue(galleryTab.isSelected, "Gallery should be the default view")
        XCTAssertFalse(app.buttons["home.mode.files"].isSelected)
    }

    /// Opens Files, which starts on Recents.
    private func showFiles() {
        focusSpatially(app.buttons["home.mode.files"])
        remote.press(.select)
        let recentsTab = app.buttons["files.mode.recents"]
        XCTAssertTrue(recentsTab.waitForExistence(timeout: 3))
        XCTAssertTrue(recentsTab.isSelected, "Files should start on Recents")
    }

    /// Gallery's library buttons sit at the right, below Downloaded Subtitles,
    /// so the way there from the fixture's single card is along the top bar.
    private func focusLibrarySettings() {
        focusSpatially(app.buttons["home.subtitles"])
        remote.press(.down)
        focusSpatially(app.buttons["gallery.settings"])
    }

    private func showBrowse() {
        showFiles()
        let browseTab = app.buttons["files.mode.browse"]
        focusSpatially(browseTab)
        remote.press(.select)
        XCTAssertTrue(app.buttons["browser.item./Shows"].waitForExistence(timeout: 3))
        // Selecting a tab leaves focus on it; step down into the folder grid.
        let focusedItem = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'browser.item.' AND hasFocus == true")).firstMatch
        for _ in 0..<4 where !focusedItem.exists {
            remote.press(.down)
            Thread.sleep(forTimeInterval: 0.25)
        }
        XCTAssertTrue(focusedItem.exists, "Focus should reach the folder grid")
        // Start from the first card, where focus used to land at launch.
        let first = app.buttons["browser.item./Shows"]
        for _ in 0..<6 where !first.hasFocus {
            remote.press(.left)
            Thread.sleep(forTimeInterval: 0.2)
        }
        XCTAssertTrue(first.hasFocus)
    }

    private func loginForm(username: String) {
        let server = app.textFields["connection.server"]
        XCTAssertTrue(server.waitForExistence(timeout: 3))
        XCTAssertEqual(server.value as? String, "https://alist.example")
        let usernameField = app.textFields["connection.username"]
        XCTAssertTrue(usernameField.exists)
        XCTAssertEqual(usernameField.value as? String, username)
        let password = app.secureTextFields["connection.password"]
        XCTAssertTrue(password.exists)
    }



    private func openAndDismissPlayer(_ item: XCUIElement, direction: XCUIRemote.Button) {
        XCTAssertTrue(item.waitForExistence(timeout: 3))
        focusAndSelect(item, direction: direction)
        let done = app.buttons["player.done"]
        XCTAssertTrue(done.waitForExistence(timeout: 3))
        remote.press(.menu)
        XCTAssertFalse(done.waitForExistence(timeout: 1))
        remote.press(.menu)
        XCTAssertTrue(item.waitForExistence(timeout: 3))
        expectation(for: NSPredicate(format: "value == 'focused'"), evaluatedWith: item)
        waitForExpectations(timeout: 3)
    }

    private func attachScreenshot(named name: String) {
        Thread.sleep(forTimeInterval: 0.6)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func focusAndSelect(
        _ element: XCUIElement,
        direction: XCUIRemote.Button
    ) {
        focus(element, direction: direction)
        remote.press(.select)
    }

    private func waitForFocus(_ element: XCUIElement) {
        let deadline = Date().addingTimeInterval(3)
        while !element.hasFocus && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.1)
        }
        XCTAssertTrue(element.hasFocus, app.debugDescription)
    }

    /// Presses one direction at a time, so it only reaches elements in line
    /// with the current focus. Use `focusSpatially` for anything off that line,
    /// such as the second button of a header.
    private func focus(_ element: XCUIElement, direction: XCUIRemote.Button) {
        for candidate in [direction, .down, .up, .right, .left] {
            for _ in 0..<8 where !element.hasFocus {
                remote.press(candidate)
                Thread.sleep(forTimeInterval: 0.15)
            }
        }
        XCTAssertTrue(element.hasFocus, "Could not focus \(element)")
    }

    /// Moves focus toward `element` by comparing on-screen positions, for
    /// layouts where options sit side by side rather than in one column.
    private func focusSpatially(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 3))
        for _ in 0..<16 where !element.hasFocus {
            let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
            guard focused.exists else { remote.press(.down); continue }
            let dy = element.frame.midY - focused.frame.midY
            let dx = element.frame.midX - focused.frame.midX
            if abs(dy) > element.frame.height / 2 {
                remote.press(dy > 0 ? .down : .up)
            } else {
                remote.press(dx > 0 ? .right : .left)
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        XCTAssertTrue(element.hasFocus, "Could not focus \(element)")
    }

    private func waitForValue(_ value: String, element: XCUIElement) {
        let matches = expectation(for: NSPredicate(format: "value == %@", value), evaluatedWith: element)
        wait(for: [matches], timeout: 3)
    }

    private func waitForPlaybackLabel(_ label: String, element: XCUIElement) {
        let playbackState = expectation(for: NSPredicate(format: "label == %@", label), evaluatedWith: element)
        wait(for: [playbackState], timeout: 3)
    }
}

private extension XCUIElement {
    func waited(_ timeout: TimeInterval = 5) -> XCUIElement {
        XCTAssertTrue(waitForExistence(timeout: timeout), "\(self) never appeared")
        return self
    }
}
