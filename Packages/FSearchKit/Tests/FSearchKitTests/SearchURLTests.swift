import FSearchKit
import Foundation
import Testing

@Suite
struct SearchURLTests {
    private func parse(_ raw: String) -> SearchURL? {
        guard let url = URL(string: raw) else { return nil }
        return SearchURL.parse(url)
    }

    @Test func parsesEmptyAndPlainQueries() {
        #expect(parse("fsearch://search") == SearchURL(query: "", mode: .names))
        #expect(parse("fsearch://search/") == SearchURL(query: "", mode: .names))
        #expect(parse("fsearch://search?q=") == SearchURL(query: "", mode: .names))
        #expect(parse("fsearch://search?q") == SearchURL(query: "", mode: .names))
        #expect(parse("fsearch://search?q=invoice") == SearchURL(query: "invoice", mode: .names))
        #expect(parse("fsearch://search?q=invoice%20ext%3Apdf") == SearchURL(query: "invoice ext:pdf", mode: .names))
    }

    @Test func schemeHostAndModeAreCaseInsensitive() {
        #expect(parse("FSEARCH://SEARCH?q=heron") == SearchURL(query: "heron", mode: .names))
        #expect(parse("FSearch://Search/?Q=TODO&MODE=CONTENT") == SearchURL(query: "TODO", mode: .content))
        #expect(parse("fsearch://search?q=SearchModel&mode=Symbols") == SearchURL(query: "SearchModel", mode: .symbols))
        #expect(parse("fsearch://search?q=heron&mode=NAMES") == SearchURL(query: "heron", mode: .names))
    }

    @Test func supportsContentAndSymbolsModes() {
        #expect(parse("fsearch://search?q=TODO&mode=content") == SearchURL(query: "TODO", mode: .content))
        #expect(parse("fsearch://search?q=SearchModel&mode=symbols") == SearchURL(query: "SearchModel", mode: .symbols))
        #expect(parse("fsearch://search?mode=content") == SearchURL(query: "", mode: .content))
        #expect(parse("fsearch://search?mode=symbols") == SearchURL(query: "", mode: .symbols))
    }

    @Test func preservesLiteralPlusTrailingSpaceAndUnicode() {
        #expect(parse("fsearch://search?q=c++") == SearchURL(query: "c++", mode: .names))
        #expect(parse("fsearch://search?q=c%2B%2B") == SearchURL(query: "c++", mode: .names))
        #expect(parse("fsearch://search?q=in%3A~%2FDeveloper%20") == SearchURL(query: "in:~/Developer ", mode: .names))
        #expect(parse("fsearch://search?q=caf%C3%A9") == SearchURL(query: "café", mode: .names))
        #expect(parse("fsearch://search?q=%E6%97%A5%E6%9C%AC%E8%AA%9E") == SearchURL(query: "日本語", mode: .names))
    }

    @Test func lastQueryAndModeWinAndUnknownParamsAreIgnored() {
        #expect(parse("fsearch://search?q=first&q=second") == SearchURL(query: "second", mode: .names))
        #expect(parse("fsearch://search?mode=content&mode=symbols&q=x") == SearchURL(query: "x", mode: .symbols))
        #expect(parse("fsearch://search?q=foo&source=raycast&action=trash") == SearchURL(query: "foo", mode: .names))
        #expect(parse("fsearch://search?q=foo#ignored") == SearchURL(query: "foo", mode: .names))
    }

    @Test func sanitizesLineBreaksTabsAndControlCharacters() {
        #expect(parse("fsearch://search?q=one%0Atwo%0D%0Athree%0Dfour%09five") == SearchURL(query: "one two three four five", mode: .names))
        #expect(parse("fsearch://search?q=a%E2%80%A8b%E2%80%A9c") == SearchURL(query: "a b c", mode: .names))
        #expect(parse("fsearch://search?q=foo%00bar%1Bbaz%7Fqux") == SearchURL(query: "foobarbazqux", mode: .names))
        #expect(SearchURL(query: "line1\r\nline2\0\u{001B}").query == "line1 line2")
    }

    @Test func capsQueryLengthWithoutSplittingGraphemes() {
        let long = String(repeating: "a", count: SearchURL.maxQueryLength + 250)
        let parsed = parse("fsearch://search?q=\(long)")
        #expect(parsed?.query.unicodeScalars.count == SearchURL.maxQueryLength)

        // Multi-scalar emoji at the boundary must not be split mid-cluster.
        let family = "👨‍👩‍👧‍👦"  // 7 Unicode scalars
        #expect(family.unicodeScalars.count > 1)
        let prefix = String(repeating: "x", count: SearchURL.maxQueryLength - 1)
        let capped = SearchURL(query: prefix + family)
        #expect(capped.query == prefix)
        #expect(capped.query.unicodeScalars.count <= SearchURL.maxQueryLength)
    }

    @Test func rejectsUnknownSchemesHostsPathsAuthorityAndModes() {
        let bad = [
            "https://search?q=foo",
            "http://fsearch/search?q=foo",
            "file:///etc/passwd",
            "vscode://file/p/main.swift",
            "fsearch://",
            "fsearch:///search?q=foo",
            "fsearch://open?path=/etc/passwd",
            "fsearch://trash?path=/tmp/a",
            "fsearch://settings",
            "fsearch://search/extra?q=foo",
            "fsearch://user@search?q=foo",
            "fsearch://user:pass@search?q=foo",
            "fsearch://search:8080?q=foo",
            "fsearch://search?q=foo&mode=bogus",
            "fsearch://search?q=foo&mode=",
            "fsearch://search?q=foo&mode",
            "fsearch://search?mode=bogus&mode=content",
            "fsearch:search?q=foo",
        ]
        for raw in bad {
            #expect(parse(raw) == nil, "expected nil for \(raw)")
        }
    }

    @Test func buildsURLAndRoundTrips() {
        #expect(SearchURL().url.absoluteString == "fsearch://search")
        #expect(SearchURL(query: "", mode: .content).url.absoluteString == "fsearch://search?mode=content")
        #expect(SearchURL(query: "", mode: .symbols).url.absoluteString == "fsearch://search?mode=symbols")

        let samples: [SearchURL] = [
            SearchURL(query: "", mode: .names),
            SearchURL(query: "invoice ext:pdf", mode: .names),
            SearchURL(query: "TODO & FIXME = 100% #1 c++ \"a b\"", mode: .content),
            SearchURL(query: "café 日本語 🔍", mode: .symbols),
            SearchURL(query: "in:~/Developer ", mode: .names),
            SearchURL(query: "report", mode: .names, interface: .window),
            SearchURL(query: "TODO", mode: .content, interface: .panel),
        ]
        for sample in samples {
            #expect(SearchURL.parse(sample.url) == sample, "round-trip failed for \(sample)")
        }
    }

    @Test func supportsSearchInterfaceOverrideAndResolution() {
        #expect(SearchInterface.resolve(nil) == .panel)
        #expect(SearchInterface.resolve("") == .panel)
        #expect(SearchInterface.resolve("unknown") == .panel)
        #expect(SearchInterface.resolve("panel") == .panel)
        #expect(SearchInterface.resolve("WINDOW") == .window)
        #expect(SearchInterface.parseOverride("panel") == .panel)
        #expect(SearchInterface.parseOverride("Window") == .window)
        #expect(SearchInterface.parseOverride("invalid") == nil)
        #expect(!SearchInterface.panel.displayName.isEmpty)
        #expect(!SearchInterface.window.displayName.isEmpty)

        #expect(parse("fsearch://search?q=doc&ui=window") == SearchURL(query: "doc", mode: .names, interface: .window))
        #expect(parse("fsearch://search?q=doc&mode=content&ui=PANEL") == SearchURL(query: "doc", mode: .content, interface: .panel))
        #expect(parse("fsearch://search?q=doc&ui=bogus") == nil)
        #expect(parse("fsearch://search?q=doc&ui=") == nil)
        #expect(SearchURL(query: "doc", interface: .window).url.absoluteString == "fsearch://search?q=doc&ui=window")
    }

    @Test func fromSearchWindowEncodesNamesQueryAndChipsAndRoundTrips() throws {
        let chip = SearchFilterChip(kind: .ext, value: "pdf")
        let plain = SearchURL.fromSearchWindow(query: "invoice", mode: .names, chips: [chip])
        #expect(plain == SearchURL(query: "ext:pdf invoice", mode: .names, interface: .window))
        #expect(SearchURL.parse(plain.url) == plain)

        let withOptions = SearchURL.fromSearchWindow(
            query: "Invoice",
            mode: .names,
            options: SearchMatchOptions(matchCase: true),
            chips: [SearchFilterChip(kind: .ext, value: "swift")]
        )
        #expect(
            withOptions
                == SearchURL(
                    query: "ext:swift Invoice",
                    mode: .names,
                    interface: .window,
                    options: SearchMatchOptions(matchCase: true)
                )
        )
        #expect(SearchURL.parse(withOptions.url) == withOptions)

        // Multi-term names search with options requiring ClientFilter must preserve all constraints on round-trip.
        let multiTermOptions = SearchMatchOptions(wholeWord: true, searchInPath: true)
        let multiTerm = SearchURL.fromSearchWindow(query: "alpha beta", mode: .names, options: multiTermOptions)
        let parsedMultiTerm = try #require(SearchURL.parse(multiTerm.url))
        #expect(parsedMultiTerm == multiTerm)
        #expect(parsedMultiTerm.options == multiTermOptions)
        let originalCompiled = SearchWindowQuery.compile(rawQuery: "alpha beta", mode: .names, options: multiTermOptions)
        let restoredCompiled = SearchWindowQuery.compile(
            rawQuery: parsedMultiTerm.query, mode: parsedMultiTerm.mode, options: parsedMultiTerm.options)
        #expect(restoredCompiled == originalCompiled)

        let inlineGrep = SearchURL.fromSearchWindow(
            query: "grep:TODO",
            mode: .names,
            options: SearchMatchOptions(matchCase: true),
            chips: [SearchFilterChip(kind: .ext, value: "swift")]
        )
        #expect(inlineGrep.mode == .names)
        #expect(inlineGrep.interface == .window)
        #expect(inlineGrep.options == SearchMatchOptions(matchCase: true))
        #expect(!inlineGrep.query.contains("limit:1000"))
        #expect(QuerySplit.contentSearch(inlineGrep.query)?.pattern == "TODO")
        #expect(QuerySplit.contentSearch(inlineGrep.query)?.q == "ext:swift")
        #expect(SearchURL.parse(inlineGrep.url) == inlineGrep)
    }

    @Test func parsesAndEncodesMatchOptionQueryItems() throws {
        let all = SearchMatchOptions(matchCase: true, wholeWord: true, regex: true, searchInPath: true)
        let built = SearchURL(query: "func\\s+open", mode: .content, interface: .window, options: all)
        let parsed = try #require(SearchURL.parse(built.url))
        #expect(parsed == built)
        #expect(built.url.absoluteString.contains("case=1"))
        #expect(built.url.absoluteString.contains("word=1"))
        #expect(built.url.absoluteString.contains("regex=1"))
        #expect(built.url.absoluteString.contains("path=1"))

        // True/false spellings and default omission.
        #expect(
            parse("fsearch://search?q=foo&case=true&word=0&regex=false&path=1")?.options
                == SearchMatchOptions(matchCase: true, wholeWord: false, regex: false, searchInPath: true)
        )
        #expect(!SearchURL(query: "foo").url.absoluteString.contains("case="))

        // Reject malformed option values.
        for bad in ["case=yes", "word=", "regex=2", "path=bogus"] {
            #expect(parse("fsearch://search?q=foo&\(bad)") == nil)
        }
    }

    @Test func fromSearchWindowPreservesContentAndSymbolsWithoutInjectingLimit() throws {
        let extChip = SearchFilterChip(kind: .ext, value: "swift")
        let contentOpts = SearchMatchOptions(matchCase: true, regex: true)
        let content = SearchURL.fromSearchWindow(query: "func\\s+open", mode: .content, options: contentOpts, chips: [extChip])
        #expect(content.mode == .content)
        #expect(content.interface == .window)
        #expect(content.options == contentOpts)
        #expect(!content.query.contains("limit:1000"))
        #expect(QuerySplit.split(content.query) == (pattern: "func\\s+open", filters: "ext:swift"))
        let parsedContent = try #require(SearchURL.parse(content.url))
        #expect(parsedContent == content)
        #expect(
            SearchWindowQuery.compile(rawQuery: parsedContent.query, mode: parsedContent.mode, options: parsedContent.options)
                == SearchWindowQuery.compile(rawQuery: "func\\s+open", mode: .content, options: contentOpts, chips: [extChip])
        )

        let typeChip = SearchFilterChip(kind: .type, value: "code")
        let symbols = SearchURL.fromSearchWindow(query: "SearchModel limit:25", mode: .symbols, chips: [typeChip])
        #expect(symbols.mode == .symbols)
        #expect(symbols.interface == .window)
        #expect(!symbols.query.contains("limit:1000"))
        #expect(QuerySplit.split(symbols.query).pattern == "SearchModel")
        #expect(QuerySplit.limit(symbols.query) == 25)
        #expect(symbols.query.contains("type:code"))
        #expect(SearchURL.parse(symbols.url) == symbols)
    }

    @Test func fromSearchWindowEncodesBlankQueryWithChipsOnly() {
        let chips = [
            SearchFilterChip(kind: .type, value: "code"),
            SearchFilterChip(kind: .modified, value: "<7d"),
        ]
        let namesOnlyChips = SearchURL.fromSearchWindow(query: "   ", mode: .names, chips: chips)
        #expect(namesOnlyChips == SearchURL(query: "type:code mtime:<7d", mode: .names, interface: .window))
        #expect(SearchURL.parse(namesOnlyChips.url) == namesOnlyChips)

        let contentOnlyChips = SearchURL.fromSearchWindow(query: "\n ", mode: .content, chips: chips)
        #expect(contentOnlyChips == SearchURL(query: "type:code mtime:<7d", mode: .content, interface: .window))
        #expect(SearchURL.parse(contentOnlyChips.url) == contentOnlyChips)
    }

    @Test func fromSearchWindowHandlesBlankQueryWithNoChips() {
        for mode in SearchMode.allCases {
            let empty = SearchURL.fromSearchWindow(query: "  \n ", mode: mode)
            #expect(empty == SearchURL(query: "", mode: mode, interface: .window))
            #expect(SearchURL.parse(empty.url) == empty)
        }
    }
}
