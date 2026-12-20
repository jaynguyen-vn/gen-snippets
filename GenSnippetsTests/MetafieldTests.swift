import XCTest
@testable import GenSnippets

final class MetafieldTests: XCTestCase {
    private let service = MetafieldService.shared

    func testPreviewAndInsertionUseTrimmedKeysAndLiteralValues() {
        let template = "👋 {{ name :Guest}} · {{name}} · {{note}} · {{missing}}"
        let fields = service.extractMetafields(template)
        XCTAssertEqual(fields.map(\.key), ["name", "note", "missing"])
        XCTAssertEqual(fields.first?.defaultValue, "Guest")
        let values = ["name": "Hà", "note": #"$1 \path {{name}}"#]
        XCTAssertEqual(service.replaceMetafields(template, with: values),
                       #"👋 Hà · Hà · $1 \path {{name}} · {{missing}}"#)
    }

    func testKeywordsAndIncompleteFieldsArePreserved() {
        let text = "{time} {{name"
        XCTAssertFalse(service.containsMetafields(text))
        XCTAssertEqual(service.replaceMetafields(text, with: ["name": "A"]), text)
    }
}
