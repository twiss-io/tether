import Foundation
import Testing
@testable import RemoteClient

@Test func codeFencesBecomeCodeBlocks() {
    let blocks = AnswerFormatter.blocks("Run this:\n```swift\nlet x = 1\n```\nDone.")
    #expect(blocks == [.text("Run this:"), .code("let x = 1"), .text("Done.")])
}

@Test func snakeCaseAndPathsSurviveMarkdown() {
    #expect(AnswerFormatter.escapedMarkdown("Edit __init__.py and my_file_name.txt") == "Edit \\_\\_init\\_\\_.py and my\\_file\\_name.txt")
    #expect(AnswerFormatter.escapedMarkdown("This is **bold** and `code`") == "This is **bold** and `code`")
    #expect(AnswerFormatter.escapedMarkdown("2 * 3 * 4 = 24") == "2 \\* 3 \\* 4 = 24")
}

@Test func unclosedFenceStillShowsEverything() {
    #expect(AnswerFormatter.blocks("```\nhalf") == [.code("half")])
}
