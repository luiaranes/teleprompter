import Testing
@testable import PrompterCore

@Suite struct NormalizerTests {
    @Test func lowercasesAndStripsPunctuation() {
        #expect(Normalizer.tokens(from: "Hello, World! (Really?)") == ["hello", "world", "really"])
    }

    @Test func removesApostrophesWithoutSplitting() {
        #expect(Normalizer.tokens(from: "Don't can\u{2019}t it's") == ["dont", "cant", "its"])
    }

    @Test func foldsDiacritics() {
        #expect(Normalizer.tokens(from: "Café naïve Zoë") == ["cafe", "naive", "zoe"])
    }

    @Test func splitsHyphensAndDashes() {
        #expect(Normalizer.tokens(from: "well-known \u{2014} fact") == ["well", "known", "fact"])
    }

    @Test func expandsNumbers() {
        #expect(Normalizer.tokens(from: "2024") == ["two", "thousand", "twenty", "four"])
        #expect(Normalizer.tokens(from: "1,000") == ["one", "thousand"])
        #expect(Normalizer.tokens(from: "$5") == ["five"])
        #expect(Normalizer.tokens(from: "10th") == ["ten"])
        #expect(Normalizer.tokens(from: "3.5") == ["three", "point", "five"])
    }

    @Test func spokenAndWrittenNumbersMatch() {
        #expect(Normalizer.tokens(from: "two thousand twenty four") == Normalizer.tokens(from: "2024"))
        #expect(Normalizer.tokens(from: "two thousand twenty-four") == Normalizer.tokens(from: "2024"))
    }

    @Test func punctuationOnlyWordYieldsNothing() {
        #expect(Normalizer.tokens(from: "--- ... !") == [])
    }

    @Test func stopwordWeights() {
        #expect(Normalizer.weight(for: "the") == 0.3)
        #expect(Normalizer.weight(for: "telescope") == 1.0)
    }

    @Test func similarity() {
        #expect(TokenSimilarity.sim("cat", "cat") == 1.0)
        #expect(TokenSimilarity.sim("cat", "dog") == 0)
        #expect(TokenSimilarity.sim("tomatoes", "tomatos") > 0.75)
        #expect(TokenSimilarity.sim("cat", "car") == 0)
        #expect(TokenSimilarity.levenshteinRatio("", "") == 1)
    }
}
