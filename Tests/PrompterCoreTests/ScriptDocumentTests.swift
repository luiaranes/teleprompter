import Testing
@testable import PrompterCore

@Suite struct ScriptDocumentTests {
    @Test func parsesParagraphsAndLines() {
        let doc = ScriptDocument(text: "Hello there. How are you?\n\nSecond paragraph here.")
        #expect(doc.lines.count == 3)
        #expect(doc.lines[0].text == "Hello there.")
        #expect(doc.lines[1].text == "How are you?")
        #expect(doc.lines[2].startsParagraph)
        #expect(!doc.lines[1].startsParagraph)
        #expect(doc.lines.map(\.paragraph) == [0, 0, 1])
    }

    @Test func tokensMapToLines() {
        let doc = ScriptDocument(text: "One two three. Four five.")
        #expect(doc.tokens.map(\.norm) == ["one", "two", "three", "four", "five"])
        #expect(doc.tokens.map(\.lineIndex) == [0, 0, 0, 1, 1])
        #expect(doc.lines[1].tokenRange == 3..<5)
        #expect(doc.firstToken(ofLine: 1) == 3)
        #expect(doc.lineIndex(forCursor: -1) == 0)
        #expect(doc.lineIndex(forCursor: 4) == 1)
    }

    @Test func longSentencesAreChunked() {
        let words = (0..<20).map { "word" + String(UnicodeScalar(UInt8(97 + $0))) }.joined(separator: " ")
        let doc = ScriptDocument(text: words, maxWordsPerLine: 8)
        #expect(doc.lines.count == 3)
        #expect(doc.lines.allSatisfy { $0.tokenRange.count <= 8 })
        #expect(doc.tokens.count == 20)
    }

    @Test func digitsExpandIntoSharedRangeTokens() {
        let doc = ScriptDocument(text: "In 2024 we won")
        #expect(doc.tokens.map(\.norm) == ["in", "two", "thousand", "twenty", "four", "we", "won"])
        let r = doc.tokens[1].range
        #expect(String(doc.plainText[r]) == "2024")
        #expect(doc.tokens[1...4].allSatisfy { $0.range == r && $0.lineIndex == 0 })
    }

    @Test func stopwordWeights() {
        let doc = ScriptDocument(text: "the telescope")
        #expect(doc.tokens.map(\.weight) == [0.3, 1.0])
    }

    @Test func stripsMarkdown() {
        let md = "# Title\n\nSome **bold** and _italic_ with a [link](http://x.y).\n\n- item one\n1. item two\n> quote\n\n---\n`code`"
        let doc = ScriptDocument(text: md, isMarkdown: true)
        #expect(!doc.plainText.contains("#"))
        #expect(!doc.plainText.contains("*"))
        #expect(!doc.plainText.contains("http"))
        #expect(doc.tokens.map(\.norm).prefix(8) == ["title", "some", "bold", "and", "italic", "with", "a", "link"])
        #expect(doc.lines.first?.text == "Title")
        #expect(doc.lines.map(\.paragraph).max()! >= 2)
    }

    @Test func plainTextKeepsMarkdownCharsWhenNotMarkdown() {
        let doc = ScriptDocument(text: "a * b")
        #expect(doc.plainText == "a * b")
    }

    @Test func emptyAndWhitespaceScripts() {
        let doc = ScriptDocument(text: "  \n\n ")
        #expect(doc.isEmpty && doc.lines.isEmpty)
        #expect(doc.firstToken(ofLine: 3) == 0)
        #expect(doc.lineIndex(forCursor: 5) == 0)
    }

    @Test func crlfHandled() {
        let doc = ScriptDocument(text: "one two\r\n\r\nthree four")
        #expect(doc.lines.count == 2)
        #expect(doc.lines[1].startsParagraph)
    }
}
