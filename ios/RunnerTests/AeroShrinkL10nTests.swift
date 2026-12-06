import XCTest
@testable import Runner

final class AeroShrinkL10nTests: XCTestCase {
    private let suiteName = "group.com.tbapp.aeroshrink"
    private let key = "app_locale_override"

    override func tearDown() {
        UserDefaults(suiteName: suiteName)?.removeObject(forKey: key)
        super.tearDown()
    }

    func testLoadsVietnameseEnglishArabicAndJapanese() {
        let cases: [(String, String, String)] = [
            ("vi", "ios.bedside.lifetime", "Cần mở Trọn đời để dùng chế độ đầu giường."),
            ("en", "ios.share.button", "Compress & Share"),
            ("ar", "ios.share.button", "ضغط ومشاركة"),
            ("ja", "ios.share.button", "圧縮して共有"),
        ]
        for (tag, stringKey, expected) in cases {
            UserDefaults(suiteName: suiteName)?.set(tag, forKey: key)
            XCTAssertEqual(AeroShrinkL10n.lookup(stringKey), expected, tag)
        }
    }

    func testPreferredChineseAndPortugueseResolution() {
        XCTAssertEqual(AeroShrinkL10n.resolvePreferred("zh-Hant-TW"), "zh-Hant")
        XCTAssertEqual(AeroShrinkL10n.resolvePreferred("zh-TW"), "zh-Hant")
        XCTAssertEqual(AeroShrinkL10n.resolvePreferred("zh-HK"), "zh-Hant")
        XCTAssertEqual(AeroShrinkL10n.resolvePreferred("zh-Hans-CN"), "zh-Hans")
        XCTAssertEqual(AeroShrinkL10n.resolvePreferred("zh-CN"), "zh-Hans")
        XCTAssertEqual(AeroShrinkL10n.resolvePreferred("pt-BR"), "pt")
        XCTAssertEqual(AeroShrinkL10n.resolvePreferred("xx"), "xx")
        XCTAssertEqual(AeroShrinkL10n.lprojName("pt"), "pt-BR")
        XCTAssertEqual(AeroShrinkL10n.lprojName("zh-Hant"), "zh-Hant")
    }
}
