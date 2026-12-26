import XCTest
@testable import AListTV

final class SubtitleCueTests: XCTestCase {
    func testParsesMultilineSRT() throws {
        let cues = try SubtitleCueParser.parse(data: Data("\u{FEFF}1\r\n00:00:01,000 --> 00:00:03.500\r\nHello\r\nWorld\r\n".utf8), fileName: "sample.srt")
        XCTAssertEqual(cues.count, 1)
        XCTAssertEqual(cues[0].text, "Hello\nWorld")
        XCTAssertEqual(SubtitleCueParser.activeCues(in: cues, at: 1).count, 1)
        XCTAssertTrue(SubtitleCueParser.activeCues(in: cues, at: 3.5).isEmpty)
    }

    func testParsesASSDialogueAndNormalizesOverrides() throws {
        let source = "[Events]\nDialogue: 0,0:00:01.00,0:00:03.50,Default,Name,0,0,0,,{\\i1}Hello,\\Nworld"
        let cues = try SubtitleCueParser.parse(data: Data(source.utf8), fileName: "sample.ass")
        XCTAssertEqual(cues.map(\.text), ["Hello,\nworld"])
    }

    func testReadsChineseEncodingsAndUTF16() throws {
        func encoding(_ value: CFStringEncodings) -> String.Encoding {
            String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(value.rawValue)))
        }
        let simplified = "1\n00:00:01,000 --> 00:00:03,000\n我们还没有准备好，请再等一会儿。\n\n2\n00:00:04,000 --> 00:00:05,000\n你说什么？这是不可能的！"
        let traditional = "1\n00:00:01,000 --> 00:00:03,000\n我們還沒有準備好，請再等一會兒。\n\n2\n00:00:04,000 --> 00:00:05,000\n你說什麼？這是不可能的！"
        for (text, encoding) in [(simplified, encoding(.GB_18030_2000)), (traditional, encoding(.big5)), (simplified, .utf16)] {
            XCTAssertEqual(SubtitleCueParser.decode(try XCTUnwrap(text.data(using: encoding))).trimmingCharacters(in: ["\u{FEFF}"]), text)
        }
        // One damaged byte must not turn a UTF-8 file into another encoding.
        XCTAssertTrue(SubtitleCueParser.decode(Data(simplified.utf8) + [0xFF]).contains("我们还没有准备好"))
    }

    func testDropsMarkupAndDrawings() throws {
        let srt = "1\n00:00:01,000 --> 00:00:03,000\n{\\an8}<i>Hello</i> <font color=\"#fff\">3 < 4</font>"
        XCTAssertEqual(try SubtitleCueParser.parse(data: Data(srt.utf8), fileName: "a.srt").map(\.text), ["Hello 3 < 4"])
        let ass = "[Events]\nDialogue: 0,0:00:01.00,0:00:03.50,Default,,0,0,0,,{\\pos(1,2)\\p1}m 0 0 l 100 0\nDialogue: 0,0:00:01.00,0:00:03.50,Default,,0,0,0,,{\\pos(1,2)}Words"
        XCTAssertEqual(try SubtitleCueParser.parse(data: Data(ass.utf8), fileName: "a.ass").map(\.text), ["Words"])
    }

    @MainActor
    func testOverlayOffsetShiftsCuesAtTheCurrentTime() {
        let overlay = SubtitleOverlayModel()
        overlay.install([SubtitleCue(start: 10, end: 12, text: "Hello")])
        overlay.update(time: 12.5)
        XCTAssertNil(overlay.activeText)

        overlay.setOffset(1)
        XCTAssertEqual(overlay.activeText, "Hello", "a later offset re-evaluates without waiting for the next tick")

        overlay.update(time: 10.5)
        XCTAssertNil(overlay.activeText, "the cue now starts at 11s")
    }
}
