import Testing
@testable import CormorantCore

@Suite struct PageCommandTests {
    @Test func typingTheStartOfItsWordsFindsIt() {
        #expect(PageCommand.matching("cop") == [.copyURL, .copyRawURL])
        #expect(PageCommand.matching("Copy URL") == [.copyURL, .copyRawURL])
        #expect(PageCommand.matching("copy raw") == [.copyRawURL])
        #expect(PageCommand.matching("raw url") == [.copyRawURL])
        #expect(PageCommand.matching("  copy   ra ") == [.copyRawURL])
        // What the Mac called it before.
        #expect(PageCommand.matching("copy link") == [.copyURL, .copyRawURL])
        #expect(PageCommand.matching("raw link") == [.copyRawURL])
    }

    @Test func nothingOrTooLittleTypedFindsNone() {
        #expect(PageCommand.matching(nil).isEmpty)
        #expect(PageCommand.matching("co").isEmpty)
        #expect(PageCommand.matching("c u").isEmpty)
    }

    @Test func otherTextFindsNone() {
        #expect(PageCommand.matching("cormorant").isEmpty)
        #expect(PageCommand.matching("copy page").isEmpty)
        #expect(PageCommand.matching("example.com/copy").isEmpty)
    }
}
