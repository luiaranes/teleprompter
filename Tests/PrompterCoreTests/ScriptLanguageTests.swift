import Testing
@testable import PrompterCore

@Suite struct ScriptLanguageTests {
    /// Short synthetic Tagalog text written for this test.
    static let tagalog = """
    Magandang umaga sa inyong lahat. Ngayong araw ay pag-uusapan natin kung paano magluto ng masarap na adobo.
    Una, kailangan natin ng baboy, toyo, suka, bawang, at dahon ng laurel. Pagkatapos, ilagay ang lahat sa kaldero at hayaang kumulo.
    Maraming salamat po sa inyong pakikinig, at hanggang sa muli.
    """

    @Test func tagalogIsNotEnglish() {
        let d = ScriptLanguage.dominant(Self.tagalog)
        #expect(d != nil)
        #expect(d?.code != "en")
        #expect(!ScriptLanguage.matches(Self.tagalog, recognizerLanguage: "en"))
    }

    @Test func sampleScriptIsEnglish() {
        #expect(ScriptLanguage.dominant(sampleScript)?.code == "en")
        #expect(ScriptLanguage.matches(sampleScript, recognizerLanguage: "en"))
    }

    @Test func emptyHasNoLanguage() {
        #expect(ScriptLanguage.dominant("   ") == nil)
    }
}
