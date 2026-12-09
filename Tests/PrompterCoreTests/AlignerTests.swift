import Foundation
import Testing
@testable import PrompterCore

let sampleScript = """
Good evening everyone and welcome to the show.
Tonight we are exploring the history of lighthouses along the rocky northern coast.

The first lighthouse was built in 1822 by a stubborn engineer named Walter Gray.
He insisted that granite from the local quarry would outlast any storm.
Critics laughed, but the tower still stands today.

Later keepers climbed ninety steps every single night to light the great lamp.
Their logbooks describe fog, shipwrecks, and heroic rescues in vivid detail.
One keeper rescued fourteen sailors during a ferocious winter hurricane.

Today the lamp is automated and the keepers are gone.
Volunteers now maintain the museum and guide curious visitors upward.
Thank you for watching, and remember to protect our coastal heritage.
"""

/// Simulates a recognizer: volatile hypothesis grows word by word, optionally finalized at the end.
@discardableResult
func speak(_ aligner: inout ScriptAligner, _ text: String, final: Bool = false) -> Int {
    var buffer: [String] = []
    var moves = 0
    for w in text.split(separator: " ") {
        buffer.append(String(w))
        if aligner.process(text: buffer.joined(separator: " "), isFinal: false) { moves += 1 }
    }
    if final, aligner.process(text: buffer.joined(separator: " "), isFinal: true) { moves += 1 }
    return moves
}

func makeAligner(_ text: String = sampleScript) -> (ScriptDocument, ScriptAligner) {
    let doc = ScriptDocument(text: text)
    return (doc, ScriptAligner(tokens: doc.tokens))
}

@Suite struct AlignerTests {
    @Test func cursorStartsAtMinusOne() {
        let (_, a) = makeAligner()
        #expect(a.cursor == -1)
        #expect(a.finalizedCount == 0 && a.newSpokenTokens == 0)
    }

    @Test func firstTwoContentWordsMoveIt() {
        var (doc, a) = makeAligner()
        let moved1 = a.process(text: "good", isFinal: false)
        #expect(!moved1)
        #expect(a.cursor == -1)
        _ = doc
        // "good evening everyone" = 3 content words: cursor must move to at least token 1
        speak(&a, "good evening everyone")
        #expect(a.cursor >= 1)
    }

    @Test func straightReadIsMonotonicAndEndsAtEnd() {
        var (doc, a) = makeAligner()
        var last = -1
        let words = sampleScript.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var buffer: [String] = []
        for (i, w) in words.enumerated() {
            buffer.append(w)
            a.process(text: buffer.joined(separator: " "), isFinal: false)
            #expect(a.cursor >= last, "cursor went backward at word \(i)")
            last = a.cursor
            if w.hasSuffix(".") { a.process(text: buffer.joined(separator: " "), isFinal: true); buffer = []
                #expect(a.cursor >= last); last = a.cursor }
        }
        #expect(a.cursor >= doc.tokens.count - 3)
        #expect(a.cursor <= doc.tokens.count - 1)
    }

    @Test func skipsFiveWords() {
        var (doc, a) = makeAligner()
        speak(&a, "good evening everyone and welcome to the show", final: true)
        // skip "Tonight we are exploring the" and continue
        speak(&a, "history of lighthouses along the rocky northern coast", final: true)
        #expect(doc.tokens[a.cursor].norm == "coast")
    }

    @Test func adLibThenReanchorsWithinThreeWords() {
        var (doc, a) = makeAligner()
        speak(&a, "good evening everyone and welcome to the show", final: true)
        let before = a.cursor
        speak(&a, "so by the way I actually really love lighthouses personally you know honestly")
        #expect(a.cursor == before)
        // re-anchor: resume with script words
        let resumeStart = before + 1
        let resume = doc.tokens[resumeStart..<(resumeStart + 4)].map(\.norm).joined(separator: " ")
        speak(&a, resume)
        #expect(a.cursor >= resumeStart + 2)
    }

    @Test func repeatedPhraseGoesToNearestForward() {
        let text = "alpha bravo charlie delta echo foxtrot golf hotel india juliet kilo lima mike november oscar. "
            + "papa quebec romeo sierra tango uniform victor. alpha bravo charlie delta echo foxtrot golf."
        var (doc, a) = makeAligner(text)
        speak(&a, "alpha bravo charlie delta echo", final: true)
        #expect(a.cursor == 4)
        _ = doc
        speak(&a, "foxtrot golf hotel", final: true)
        #expect(a.cursor == 7)
    }

    @Test func repeatedPhraseFromStartPicksFirstOccurrence() {
        let text = "alpha bravo charlie delta echo foxtrot golf hotel india juliet. "
            + "kilo lima mike november oscar papa quebec romeo sierra tango. "
            + "alpha bravo charlie delta echo foxtrot golf hotel india juliet."
        var (_, a) = makeAligner(text)
        speak(&a, "alpha bravo charlie delta echo")
        #expect(a.cursor == 4)
    }

    @Test func reReadMovesBackOnlyOnFinal() {
        var (doc, a) = makeAligner()
        let words = sampleScript.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        // read the first 36 words
        speak(&a, words[0..<36].joined(separator: " "), final: true)
        let high = a.cursor
        #expect(high >= 30)
        // re-read the first sentence of the second paragraph... go back ~15 tokens
        let target = high - 14
        let reread = doc.tokens[(target - 7)...target].map(\.norm).joined(separator: " ")
        // volatile re-read: no backward movement
        a.process(text: reread, isFinal: false)
        #expect(a.cursor == high)
        // final re-read: moves back
        let moved = a.process(text: reread, isFinal: true)
        #expect(moved)
        #expect(a.cursor < high)
        #expect(abs(a.cursor - target) <= 2)
    }

    @Test func volatileRevisionNeverMovesBack() {
        var (_, a) = makeAligner()
        speak(&a, "good evening everyone and welcome to the show tonight we are exploring")
        let c = a.cursor
        #expect(c >= 8)
        // recognizer revises hypothesis to something earlier
        a.process(text: "good evening everyone", isFinal: false)
        #expect(a.cursor == c)
    }

    @Test func oneWrongWordInFourStillAdvances() {
        var (doc, a) = makeAligner()
        speak(&a, "good evening everyone and welcome to the show", final: true)
        let start = a.cursor
        // "Tonight we are exploring" with "exploring" misheard
        speak(&a, "tonight we are exploding the history of lighthouses")
        #expect(a.cursor > start + 3)
        _ = doc
    }

    @Test func silenceNeverMoves() {
        var (_, a) = makeAligner()
        speak(&a, "good evening everyone and welcome", final: true)
        let c = a.cursor
        // repeated identical / empty updates
        for _ in 0..<20 { a.process(text: "", isFinal: false) }
        #expect(a.cursor == c)
        let again = a.process(text: "", isFinal: true)
        #expect(!again && a.cursor == c)
    }

    @Test func lostModeJumpsAcrossParagraphs() {
        var (doc, a) = makeAligner()
        speak(&a, "good evening everyone and welcome to the show", final: true)
        // jump to the last paragraph (>60 tokens away)
        speak(&a, "today the lamp is automated and the keepers are gone volunteers now maintain the museum")
        let line = doc.lineIndex(forCursor: a.cursor)
        #expect(doc.lines[line].paragraph == 3)
    }

    @Test func endOfScriptClamps() {
        var (doc, a) = makeAligner()
        speak(&a, "volunteers now maintain the museum and guide curious visitors upward", final: true)
        speak(&a, "thank you for watching and remember to protect our coastal heritage", final: true)
        #expect(a.cursor == doc.tokens.count - 1)
        speak(&a, "protect our coastal heritage heritage heritage extra words here", final: true)
        #expect(a.cursor == doc.tokens.count - 1)
    }

    @Test func emptyScriptIsSafe() {
        var (doc, a) = makeAligner("")
        #expect(doc.tokens.isEmpty)
        let moved2 = a.process(text: "hello world again", isFinal: false)
        #expect(!moved2)
        let moved3 = a.process(text: "hello world again", isFinal: true)
        #expect(!moved3)
        #expect(a.cursor == -1)
        a.setCursor(toLineStart: doc.firstToken(ofLine: 0))
        #expect(a.cursor == -1)
    }

    @Test func singleWordScriptIsSafe() {
        var (doc, a) = makeAligner("Hello")
        #expect(doc.tokens.count == 1)
        a.process(text: "hello hello hello", isFinal: true)
        #expect(a.cursor >= -1 && a.cursor <= 0)
        a.setCursor(toLineStart: 5)
        #expect(a.cursor <= 0)
    }

    @Test func numberInScriptMatchesSpokenWords() {
        var (doc, a) = makeAligner("The lighthouse opened in 2024 after careful restoration work completed.")
        speak(&a, "the lighthouse opened in two thousand twenty four after careful")
        let norm = doc.tokens[a.cursor].norm
        #expect(norm == "careful" || norm == "after")
    }

    @Test func spokenDigitsMatchSpelledScript() {
        var (doc, a) = makeAligner("The lighthouse opened in two thousand twenty four after careful restoration work completed.")
        speak(&a, "the lighthouse opened in 2024 after careful")
        let norm = doc.tokens[a.cursor].norm
        #expect(norm == "careful" || norm == "after")
    }

    @Test func shrinkingVolatileGivesZeroNewSpoken() {
        var (_, a) = makeAligner()
        a.process(text: "one two three four five", isFinal: false)
        #expect(a.spokenTotal == 5)
        #expect(a.newSpokenTokens == 5)
        a.process(text: "one two", isFinal: false)
        #expect(a.spokenTotal == 2)
        #expect(a.newSpokenTokens == 2)
        // after the cursor moves, count baseline equals total; a shrink must not go negative
        speak(&a, "good evening everyone and welcome to the show")
        let baseline = a.countAtLastAccept
        #expect(baseline > 0)
        a.process(text: "good", isFinal: false)
        #expect(a.newSpokenTokens == 0)
    }

    @Test func finalizedResultIncrementsCountAndClearsVolatile() {
        var (_, a) = makeAligner()
        a.process(text: "good evening", isFinal: false)
        #expect(a.volatileTokenCount == 2 && a.finalizedCount == 0)
        a.process(text: "good evening everyone", isFinal: true)
        #expect(a.finalizedCount == 3)
        #expect(a.volatileTokenCount == 0)
        a.process(text: "and welcome", isFinal: false)
        #expect(a.spokenTotal == 5)
        a.process(text: "and welcome to", isFinal: true)
        #expect(a.finalizedCount == 6)
    }

    @Test func manualNudgeResetsCursorToTargetLine() {
        var (doc, a) = makeAligner()
        speak(&a, "good evening everyone and welcome to the show", final: true)
        a.setCursor(toLineStart: doc.firstToken(ofLine: 4))
        #expect(a.cursor == doc.firstToken(ofLine: 4) - 1)
        #expect(a.newSpokenTokens == 0)
        a.setCursor(toLineStart: doc.firstToken(ofLine: 0))
        #expect(a.cursor == -1)
        // aligner follows from the new position
        speak(&a, "he insisted that granite from the local quarry")
        _ = doc
    }

    @Test func nudgeThenSpeakingContinuesFromNudgedLine() {
        var (doc, a) = makeAligner()
        let line = 4
        a.setCursor(toLineStart: doc.firstToken(ofLine: line))
        speak(&a, doc.lines[line].text, final: true)
        #expect(doc.lineIndex(forCursor: a.cursor) == line)
        #expect(a.cursor == doc.lines[line].tokenRange.upperBound - 1)
    }
}

// MARK: Fixture replay

struct TranscriptFixture: Decodable {
    struct Update: Decodable { let text: String; let isFinal: Bool }
    struct Check: Decodable { let after: Int; let norm: String }
    let name: String
    let script: String
    let updates: [Update]
    let checks: [Check]
}

@Suite struct FixtureReplayTests {
    static func load(_ name: String) throws -> TranscriptFixture {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try JSONDecoder().decode(TranscriptFixture.self, from: Data(contentsOf: url))
    }

    @Test(arguments: ["straight_read", "skip_sentence", "adlib_reanchor"])
    func replay(name: String) throws {
        let fx = try Self.load(name)
        let doc = ScriptDocument(text: fx.script)
        var a = ScriptAligner(tokens: doc.tokens)
        var checks = fx.checks[...]
        for (i, u) in fx.updates.enumerated() {
            a.process(text: u.text, isFinal: u.isFinal)
            while let c = checks.first, c.after == i {
                #expect(a.cursor >= 0 && doc.tokens[a.cursor].norm == c.norm,
                        "\(name): after update \(i) expected \(c.norm), cursor at \(a.cursor)")
                checks = checks.dropFirst()
            }
        }
        #expect(checks.isEmpty)
    }
}

@Suite struct AlignerFollowTests {
    @Test func resumeAfterGapDropsVolatileAndRebasesCount() {
        var (_, a) = makeAligner()
        a.process(text: "Good evening everyone and welcome", isFinal: false)
        #expect(a.volatileTokenCount > 0)
        a.resumeAfterGap()
        #expect(a.volatileTokenCount == 0)
        #expect(a.newSpokenTokens == 0)
        #expect(a.countAtLastAccept == a.finalizedCount)
    }

    @Test func followKeepsRecentFinalText() {
        var (_, a) = makeAligner()
        a.follow(to: 12)
        #expect(a.cursor == 12)
        a.follow(to: 100_000)
        #expect(a.cursor < 1000)
    }

    @Test func lostModeCanBeDisabled() {
        var (_, a) = makeAligner()
        a.config.lostModeEnabled = false
        let moved = a.process(text: "Volunteers now maintain the museum and guide curious visitors upward", isFinal: true)
        #expect(!moved) // far outside the local window; whole-script jump disabled
    }

    @Test func reportsContentMatchesOnMove() {
        var (_, a) = makeAligner()
        a.process(text: "Good evening everyone and welcome to the show", isFinal: true)
        #expect(a.cursor >= 0)
        #expect(a.lastAcceptContentMatches >= 3)
    }
}
