import Foundation
import Synchronization
import Testing

@testable import FSearchKit

@Suite struct SearchWindowQueryTests {
    @Test func filterChipsNormalizeQuoteAndExposePresets() {
        #expect(!SearchFilterChip.typePresets.isEmpty)
        #expect(!SearchFilterChip.kindPresets.isEmpty)
        #expect(!SearchFilterChip.sizePresets.isEmpty)
        #expect(!SearchFilterChip.modifiedPresets.isEmpty)
        #expect(!SearchFilterChip.folderPresets.isEmpty)

        let spaced = SearchFilterChip(kind: .folder, value: "~/My Projects")
        #expect(spaced.id == "in:~/My Projects")
        #expect(spaced.title == "in:~/My Projects")
        #expect(spaced.token == "in:\"~/My Projects\"")

        let exts = SearchFilterChip.extensionChip(" .Swift, MD , .rs, swift ")
        #expect(exts?.value == "md,rs,swift")
        #expect(exts?.token == "ext:md,rs,swift")
        #expect(SearchFilterChip.extensionChip(" , . ") == nil)
        // Folder presets use "in:" prefix so "in:Documents" never collides with type:doc's "Documents".
        #expect(SearchFilterChip.folderPresets.allSatisfy { $0.title.hasPrefix("in:") })

        let folder = SearchFilterChip.folderChip("/tmp/My Folder")
        #expect(folder?.kind == .folder)
        #expect(folder?.title == "in:My Folder")
        #expect(folder?.token == "in:\"/tmp/My Folder\"")
        #expect(SearchFilterChip.folderChip("/")?.title == "/")
        #expect(SearchFilterChip.folderChip("   ") == nil)
    }

    @Test func compilesFastPathChipsAndLimits() {
        #expect(SearchWindowQuery.compile(rawQuery: "   ", mode: .names) == .empty)

        let plain = SearchWindowQuery.compile(rawQuery: "report", mode: .names)
        #expect(plain == .names(query: "report", limit: 1000, clientFilter: nil))

        let withChips = SearchWindowQuery.compile(
            rawQuery: "report", mode: .names,
            chips: [SearchFilterChip(kind: .ext, value: "pdf"), SearchFilterChip(kind: .size, value: ">1mb")])
        #expect(withChips == .names(query: "ext:pdf size:>1mb report", limit: 1000, clientFilter: nil))

        let chipOnly = SearchWindowQuery.compile(
            rawQuery: "", mode: .names, chips: [SearchFilterChip(kind: .type, value: "code")])
        #expect(chipOnly == .names(query: "type:code", limit: 1000, clientFilter: nil))

        let explicitLimit = SearchWindowQuery.compile(rawQuery: "report limit:250", mode: .names)
        #expect(explicitLimit == .names(query: "report limit:250", limit: 250, clientFilter: nil))

        let cappedLimit = SearchWindowQuery.compile(rawQuery: "report limit:5000", mode: .names)
        #expect(cappedLimit == .names(query: "report limit:5000", limit: 1000, clientFilter: nil))
    }

    @Test func compilesMatchTogglesForSingleTermMultiTermRegexAndPath() {
        // Lone quotes with match toggles active must not trap on an empty term list.
        #expect(SearchWindowQuery.compile(rawQuery: "\"", mode: .names, options: SearchMatchOptions(matchCase: true)) == .empty)
        #expect(SearchWindowQuery.compile(rawQuery: "\"\"", mode: .names, options: SearchMatchOptions(wholeWord: true)) == .empty)
        #expect(
            SearchWindowQuery.compile(rawQuery: "ext:swift \"\"", mode: .names, options: SearchMatchOptions(searchInPath: true))
                == .names(query: "ext:swift", limit: 1000, clientFilter: nil))

        // Only filters with toggles active -> no plain terms to wrap.
        let filtersOnly = SearchWindowQuery.compile(
            rawQuery: "ext:swift", mode: .names, options: SearchMatchOptions(matchCase: true))
        #expect(filtersOnly == .names(query: "ext:swift", limit: 1000, clientFilter: nil))

        // Single term with matchCase + wholeWord + metacharacter escaping.
        let single = SearchWindowQuery.compile(
            rawQuery: "Foo.bar ext:swift", mode: .names,
            options: SearchMatchOptions(matchCase: true, wholeWord: true))
        #expect(single == .names(query: #"re:(?-i)\b(?:Foo\.bar)\b ext:swift"#, limit: 1000, clientFilter: nil))

        // Regex + searchInPath + matchCase + wholeWord.
        let regexPath = SearchWindowQuery.compile(
            rawQuery: "src/[a-z]+", mode: .names,
            options: SearchMatchOptions(matchCase: true, wholeWord: true, regex: true, searchInPath: true))
        #expect(regexPath == .names(query: #"path:(?-i)\b(?:src/[a-z]+)\b"#, limit: 1000, clientFilter: nil))

        // Regex with spaces is quoted.
        let regexSpaced = SearchWindowQuery.compile(
            rawQuery: "foo bar", mode: .names, options: SearchMatchOptions(regex: true))
        #expect(regexSpaced == .names(query: #"re:"foo bar""#, limit: 1000, clientFilter: nil))

        // Multiple plain words with matchCase: daemon gets longest anchor + exact tokens, plus clientFilter.
        let multi = SearchWindowQuery.compile(
            rawQuery: "Foo AlphaBeta", mode: .names,
            options: SearchMatchOptions(matchCase: true, wholeWord: false))
        guard case let .names(q, _, filter) = multi else {
            Issue.record("expected names query")
            return
        }
        #expect(q == "re:(?-i)AlphaBeta 'Foo 'AlphaBeta")
        #expect(filter?.matches(path: "/p/Foo_AlphaBeta.txt") == true)
        #expect(filter?.matches(path: "/p/foo_AlphaBeta.txt") == false)

        // Multiple plain words with searchInPath + wholeWord.
        let multiPath = SearchWindowQuery.compile(
            rawQuery: "src main", mode: .names,
            options: SearchMatchOptions(wholeWord: true, searchInPath: true))
        guard case let .names(pq, _, pfilter) = multiPath else {
            Issue.record("expected path names query")
            return
        }
        #expect(pq == #"path:\b(?:main)\b"#)
        #expect(pfilter?.matches(path: "/repo/src/main.swift") == true)
        #expect(pfilter?.matches(path: "/repo/src/mainly.swift") == false)
        #expect(pfilter?.matches(path: "/repo/other/main.swift") == false)
    }

    @Test func compilesContentSymbolAndInlineGrepQueries() {
        #expect(SearchWindowQuery.compile(rawQuery: "ext:swift", mode: .content) == .empty)
        #expect(SearchWindowQuery.compile(rawQuery: "grep:", mode: .names) == .empty)

        let literal = SearchWindowQuery.compile(
            rawQuery: "needle ext:swift", mode: .content, chips: [SearchFilterChip(kind: .folder, value: "~/src")])
        #expect(literal == .grep(filters: "limit:1000 in:~/src ext:swift", pattern: "needle", mode: .literal, limit: 1000))

        let caseWhole = SearchWindowQuery.compile(
            rawQuery: "foo.bar", mode: .content, options: SearchMatchOptions(matchCase: true, wholeWord: true))
        #expect(
            caseWhole
                == .grep(filters: "limit:1000", pattern: #"(?-i)\b(?:foo\.bar)\b"#, mode: .regex, limit: 1000))

        let ciRegex = SearchWindowQuery.compile(
            rawQuery: "fn\\s+\\w+", mode: .content, options: SearchMatchOptions(regex: true))
        #expect(ciRegex == .grep(filters: "limit:1000", pattern: #"(?i)fn\s+\w+"#, mode: .regex, limit: 1000))

        let sym = SearchWindowQuery.compile(rawQuery: "SearchModel", mode: .symbols)
        #expect(sym == .grep(filters: "limit:1000", pattern: "SearchModel", mode: .symbol, limit: 1000))

        let inline = SearchWindowQuery.compile(
            rawQuery: "ext:rs grep:TODO", mode: .names, options: SearchMatchOptions(matchCase: true))
        #expect(inline == .grep(filters: "limit:1000 ext:rs", pattern: "(?-i)TODO", mode: .regex, limit: 1000))

        let explicitContentLimit = SearchWindowQuery.compile(rawQuery: "needle ext:swift limit:25", mode: .content)
        #expect(
            explicitContentLimit
                == .grep(filters: "ext:swift limit:25", pattern: "needle", mode: .literal, limit: 25))

        let clampedSymbolLimit = SearchWindowQuery.compile(rawQuery: "SearchModel limit:5000", mode: .symbols)
        #expect(
            clampedSymbolLimit
                == .grep(filters: "limit:5000", pattern: "SearchModel", mode: .symbol, limit: 1000))

        let customInlineDefault = SearchWindowQuery.compile(
            rawQuery: "ext:rs grep:TODO", mode: .names, defaultLimit: 200)
        #expect(
            customInlineDefault
                == .grep(filters: "limit:200 ext:rs", pattern: "TODO", mode: .literal, limit: 200))
    }

    @Test func pageRequestClampsOffsetAndLimit() {
        let req = SearchWindowQuery.PageRequest(query: "test", mode: .names, offset: -5, limit: 0, sort: .defaultSort)
        #expect(req.offset == 0)
        #expect(req.limit == 1)
    }

    @Test func typePresetsIncludesFont() {
        let fontChip = SearchFilterChip.typePresets.first { $0.kind == .type && $0.value == "font" }
        #expect(fontChip != nil)
        #expect(fontChip?.token == "type:font")
        #expect(fontChip?.title == String(localized: "Fonts", bundle: .module))
        #expect(fontChip?.title == "Fonts")
    }

    @Test func unbalancedQuotesDoNotSwallowChipsLimitsOrRegexTokens() {
        // .names fast path with unbalanced quote + active chip: chip must not be swallowed.
        let fastUnbalanced = SearchWindowQuery.compile(
            rawQuery: "\"hello", mode: .names,
            chips: [SearchFilterChip(kind: .type, value: "code")])
        guard case let .names(fastQ, _, _) = fastUnbalanced else {
            Issue.record("expected names query")
            return
        }
        let fastSplit = QuerySplit.split(fastQ)
        #expect(fastSplit.filters == "type:code")
        #expect(fastQ.hasPrefix("type:code "))

        // .content with unbalanced quote in existingFilters + active chip: limit and chip must not be swallowed.
        let contentUnbalanced = SearchWindowQuery.compile(
            rawQuery: "TODO in:\"~/My Docs", mode: .content,
            chips: [SearchFilterChip(kind: .ext, value: "swift")])
        guard case let .grep(cFilters, cPattern, _, _) = contentUnbalanced else {
            Issue.record("expected grep query")
            return
        }
        #expect(cPattern == "TODO")
        let cWords = QuerySplit.words(cFilters)
        #expect(cWords.contains("limit:1000"))
        #expect(cWords.contains("ext:swift"))
        #expect(QuerySplit.hasLimitWord(cFilters))

        // Inline grep in .names mode with unbalanced quote in existingFilters + active chip.
        let inlineUnbalanced = SearchWindowQuery.compile(
            rawQuery: "grep:TODO in:\"~/My Docs", mode: .names,
            chips: [SearchFilterChip(kind: .ext, value: "swift")])
        guard case let .grep(iFilters, iPattern, _, _) = inlineUnbalanced else {
            Issue.record("expected inline grep query")
            return
        }
        #expect(iPattern == "TODO")
        let iWords = QuerySplit.words(iFilters)
        #expect(iWords.contains("limit:1000"))
        #expect(iWords.contains("ext:swift"))
        #expect(QuerySplit.hasLimitWord(iFilters))

        // .names with match toggles + unbalanced quote in existingFilters: chip and re:/path: must not be swallowed.
        let toggleUnbalanced = SearchWindowQuery.compile(
            rawQuery: "Foo in:\"~/My Docs", mode: .names,
            options: SearchMatchOptions(matchCase: true),
            chips: [SearchFilterChip(kind: .ext, value: "swift")])
        guard case let .names(tQ, _, _) = toggleUnbalanced else {
            Issue.record("expected names toggle query")
            return
        }
        let tWords = QuerySplit.words(tQ)
        #expect(tWords.contains("ext:swift"))
        #expect(tWords.contains("re:(?-i)Foo"))

        let pathToggleUnbalanced = SearchWindowQuery.compile(
            rawQuery: "Foo in:\"~/My Docs", mode: .names,
            options: SearchMatchOptions(matchCase: true, searchInPath: true),
            chips: [SearchFilterChip(kind: .ext, value: "swift")])
        guard case let .names(pQ, _, _) = pathToggleUnbalanced else {
            Issue.record("expected path toggle query")
            return
        }
        let pWords = QuerySplit.words(pQ)
        #expect(pWords.contains("ext:swift"))
        #expect(pWords.contains("path:(?-i)Foo"))
    }

    @Test func quoteFilterValueAndRegexQuotesEscapeSafely() {
        // Non-regex filter values strip quotes so an unclosed quote never breaks daemon word splitting.
        let noSpaceQuoted = SearchWindowQuery.quoteFilterValue("a\"b")
        #expect(!noSpaceQuoted.contains("\""))
        #expect(noSpaceQuoted == "ab")

        let spacedQuoted = SearchWindowQuery.quoteFilterValue("a \"b\"")
        #expect(spacedQuoted == "\"a b\"")

        // Regex mode preserves literal quotes as \x22 in re:/path: so daemon tokenization never strips or breaks on them.
        let reNoSpace = SearchWindowQuery.compile(
            rawQuery: "a\"b", mode: .names, options: SearchMatchOptions(regex: true))
        #expect(reNoSpace == .names(query: #"re:a\x22b"#, limit: 1000, clientFilter: nil))

        let reSpaced = SearchWindowQuery.compile(
            rawQuery: "a \"b\"", mode: .names, options: SearchMatchOptions(regex: true))
        #expect(reSpaced == .names(query: #"re:"a \x22b\x22""#, limit: 1000, clientFilter: nil))

        let pathSpaced = SearchWindowQuery.compile(
            rawQuery: "a \"b\"", mode: .names, options: SearchMatchOptions(regex: true, searchInPath: true))
        #expect(pathSpaced == .names(query: #"path:"a \x22b\x22""#, limit: 1000, clientFilter: nil))

        // Combining marks attached to U+0022 ("́) must still be stripped/escaped at the Unicode scalar level
        // so Rust's scalar-based split_words cannot break out of quotes and inject daemon filters (e.g. grep:).
        let combiningBreakout = "\"\u{0301} grep:SECRET"
        let quotedFilter = SearchWindowQuery.quoteFilterValue(combiningBreakout)
        #expect(quotedFilter == "\"\u{0301} grep:SECRET\"")
        #expect(quotedFilter.unicodeScalars.count { $0 == UnicodeScalar(0x22 as UInt8) } == 2)
        #expect(QuerySplit.contentSearch("in:\(quotedFilter)") == nil)

        if case let .names(optQ, _, _) = SearchWindowQuery.compile(
            rawQuery: combiningBreakout, mode: .names, options: SearchMatchOptions(matchCase: true))
        {
            #expect(QuerySplit.contentSearch(optQ) == nil)
            #expect(optQ.unicodeScalars.count { $0 == UnicodeScalar(0x22 as UInt8) } == 2)
        } else {
            Issue.record("expected .names for matchCase combining quote input")
        }

        if case let .names(reQ, _, _) = SearchWindowQuery.compile(
            rawQuery: combiningBreakout, mode: .names, options: SearchMatchOptions(regex: true))
        {
            #expect(QuerySplit.contentSearch(reQ) == nil)
            #expect(reQ == #"re:"\x22"# + "\u{0301} grep:SECRET\"")
            #expect(reQ.unicodeScalars.count { $0 == UnicodeScalar(0x22 as UInt8) } == 2)
        } else {
            Issue.record("expected .names for regex combining quote input")
        }

        let chipBreakout = SearchWindowQuery.compile(
            rawQuery: "", mode: .names,
            chips: [SearchFilterChip(kind: .folder, value: combiningBreakout)])
        if case let .names(chipQ, _, _) = chipBreakout {
            #expect(QuerySplit.contentSearch(chipQ) == nil)
            #expect(chipQ.unicodeScalars.count { $0 == UnicodeScalar(0x22 as UInt8) } == 2)
        } else {
            Issue.record("expected .names for folder chip combining quote input")
        }
    }

    @Test func wholeWordHandlesNonWordBoundariesInNamesAndContent() throws {
        // Single-term Names with non-word start/end must not place \b on a non-word edge.
        let env = SearchWindowQuery.compile(rawQuery: ".env", mode: .names, options: SearchMatchOptions(wholeWord: true))
        #expect(env == .names(query: #"re:(?:^|[^\p{L}\p{N}_])(?:\.env)\b"#, limit: 1000, clientFilter: nil))

        let gitignore = SearchWindowQuery.compile(rawQuery: ".gitignore", mode: .names, options: SearchMatchOptions(wholeWord: true))
        #expect(gitignore == .names(query: #"re:(?:^|[^\p{L}\p{N}_])(?:\.gitignore)\b"#, limit: 1000, clientFilter: nil))

        let cpp = SearchWindowQuery.compile(rawQuery: "c++", mode: .names, options: SearchMatchOptions(wholeWord: true))
        #expect(cpp == .names(query: #"re:\b(?:c\+\+)(?:$|[^\p{L}\p{N}_])"#, limit: 1000, clientFilter: nil))

        let mainActor = SearchWindowQuery.compile(
            rawQuery: "@MainActor", mode: .names, options: SearchMatchOptions(wholeWord: true))
        #expect(mainActor == .names(query: #"re:(?:^|[^\p{L}\p{N}_])(?:@MainActor)\b"#, limit: 1000, clientFilter: nil))

        let define = SearchWindowQuery.compile(
            rawQuery: "#define", mode: .names, options: SearchMatchOptions(wholeWord: true))
        #expect(define == .names(query: ##"re:(?:^|[^\p{L}\p{N}_])(?:\#define)\b"##, limit: 1000, clientFilter: nil))

        // Multi-term Names with non-word terms.
        let multiGitignore = SearchWindowQuery.compile(
            rawQuery: ".gitignore readme", mode: .names, options: SearchMatchOptions(wholeWord: true))
        guard case let .names(mgQ, _, mgFilter) = multiGitignore else {
            Issue.record("expected multi-term names query")
            return
        }
        #expect(mgQ.contains(#"re:(?:^|[^\p{L}\p{N}_])(?:\.gitignore)\b"#))
        #expect(mgFilter?.matches(path: "/repo/.gitignore readme.txt") == true)
        #expect(mgFilter?.matches(path: "/repo/foo.gitignore readme.txt") == false)

        let multiCpp = SearchWindowQuery.compile(
            rawQuery: "c++ primer", mode: .names, options: SearchMatchOptions(wholeWord: true))
        guard case let .names(_, _, mcFilter) = multiCpp else {
            Issue.record("expected multi-term c++ query")
            return
        }
        #expect(mcFilter?.matches(path: "/books/c++ primer.pdf") == true)
        #expect(mcFilter?.matches(path: "/books/c++20 primer.pdf") == false)

        let multiCppAnchor = SearchWindowQuery.compile(
            rawQuery: "c++ a", mode: .names, options: SearchMatchOptions(wholeWord: true))
        guard case let .names(mcaQ, _, _) = multiCppAnchor else {
            Issue.record("expected c++ anchor query")
            return
        }
        #expect(mcaQ.contains(#"re:\b(?:c\+\+)(?:$|[^\p{L}\p{N}_])"#))

        // Inside Files grep with non-word wholeWord terms.
        let grepEnv = SearchWindowQuery.compile(
            rawQuery: ".env", mode: .content, options: SearchMatchOptions(wholeWord: true))
        #expect(grepEnv == .grep(filters: "limit:1000", pattern: #"(?i)(?:^|[^\p{L}\p{N}_])(?:\.env)\b"#, mode: .regex, limit: 1000))

        let grepCpp = SearchWindowQuery.compile(
            rawQuery: "c++", mode: .content, options: SearchMatchOptions(wholeWord: true))
        #expect(grepCpp == .grep(filters: "limit:1000", pattern: #"(?i)\b(?:c\+\+)(?:$|[^\p{L}\p{N}_])"#, mode: .regex, limit: 1000))

        let grepMainActor = SearchWindowQuery.compile(
            rawQuery: "@MainActor", mode: .content, options: SearchMatchOptions(matchCase: true, wholeWord: true))
        #expect(
            grepMainActor
                == .grep(
                    filters: "limit:1000", pattern: #"(?-i)(?:^|[^\p{L}\p{N}_])(?:@MainActor)\b"#, mode: .regex, limit: 1000))

        let grepDefine = SearchWindowQuery.compile(
            rawQuery: "#define", mode: .content, options: SearchMatchOptions(wholeWord: true))
        #expect(
            grepDefine
                == .grep(filters: "limit:1000", pattern: ##"(?i)(?:^|[^\p{L}\p{N}_])(?:\#define)\b"##, mode: .regex, limit: 1000))
    }
}

@Suite struct SearchWindowRowAndSortTests {
    @Test func rowFormatsKindsSizesDisplaySafeNamesAndLines() {
        let file = SearchWindowRow(
            item: .file(Hit(path: "/tmp/a\u{202E}txt.pdf", kind: "file", size: 2048, mtime: 1_700_000_000, score: 50)))
        #expect(file.name.contains("\u{FFFD}"))
        #expect(file.kindLabel == "PDF")
        #expect(file.size == 2048)
        #expect(file.sizeFormatted != "–")
        #expect(file.modifiedAt != nil)
        #expect(!file.isDirectory)

        let dir = SearchWindowRow(item: .file(Hit(path: "/tmp/Folder", kind: "dir", size: 96, mtime: 0, score: 10)))
        #expect(dir.isDirectory)
        #expect(dir.size == nil)
        #expect(dir.sizeFormatted == "–")
        #expect(dir.modifiedAt == nil)
        #expect(dir.kindLabel == "Folder")

        let app = SearchWindowRow(item: .file(Hit(path: "/Applications/FSearch.app", kind: "dir", size: 0, mtime: 1, score: 10)))
        #expect(app.kindLabel == "Application")

        let link = SearchWindowRow(item: .file(Hit(path: "/tmp/shortcut", kind: "link", size: 12, mtime: 1, score: 10)))
        #expect(link.kindLabel == "Alias")

        let noExt = SearchWindowRow(item: .file(Hit(path: "/tmp/Makefile", kind: "file", size: 12, mtime: 1, score: 10)))
        #expect(noExt.kindLabel == "File")

        let line = SearchWindowRow(item: .line(path: "/tmp/main.swift", match: Match(line: 42, text: "  let x = 1  ")))
        #expect(line.id == "/tmp/main.swift:42")
        #expect(line.kindCode == "match")
        #expect(line.kindLabel == "SWIFT")
        #expect(line.lineNumber == 42)
        #expect(line.matchText == "let x = 1")
        #expect(line.size == nil && line.mtime == nil)
    }

    @Test func rowPreFormatsModifiedDate() {
        let dated = SearchWindowRow(
            item: .file(Hit(path: "/tmp/report.pdf", kind: "file", size: 512, mtime: 1_700_000_000, score: 10)))
        #expect(dated.modifiedAt != nil)
        #expect(!dated.modifiedFormatted.isEmpty)
        #expect(dated.modifiedFormatted != "–")
        #expect(dated.modifiedFormatted == dated.modifiedAt?.formatted(date: .abbreviated, time: .shortened))

        let zeroMtime = SearchWindowRow(
            item: .file(Hit(path: "/tmp/Folder", kind: "dir", size: 0, mtime: 0, score: 1)))
        #expect(zeroMtime.modifiedAt == nil)
        #expect(zeroMtime.modifiedFormatted == "–")

        let line = SearchWindowRow(item: .line(path: "/tmp/main.swift", match: Match(line: 3, text: "hello")))
        #expect(line.modifiedAt == nil)
        #expect(line.modifiedFormatted == "–")
    }

    @Test func grepLinesRespectCapAndPreserveMetadata() {
        let files = (0..<300).map { i in
            let matches = (0..<5).map { j in
                Match(line: j + 1, text: "  match \(i)-\(j)  ")
            }
            return FileMatches(path: "/Users/test/dir\u{202E}\(i)/file_\(i).swift", matches: matches)
        }
        let reply = GrepReply(tookUs: 420, complete: true, files: files)

        let capped = SearchWindowRow.lines(from: reply, limit: 1000)
        #expect(capped.rows.count == 1000)
        #expect(capped.hitRowCap)

        for index in [0, 4, 5, 500, 999] {
            let fileIdx = index / 5
            let matchIdx = index % 5
            let expected = SearchWindowRow(
                item: .line(path: files[fileIdx].path, match: files[fileIdx].matches[matchIdx]))
            let actual = capped.rows[index]
            #expect(actual == expected)
            #expect(actual.name == expected.name)
            #expect(actual.rawName == expected.rawName)
            #expect(actual.folder == expected.folder)
            #expect(actual.rawFolder == expected.rawFolder)
            #expect(actual.kindLabel == expected.kindLabel)
            #expect(actual.lineNumber == expected.lineNumber)
            #expect(actual.matchText == expected.matchText)
        }

        let early = SearchWindowRow.lines(from: reply, limit: 2)
        #expect(early.rows.count == 2)
        #expect(early.hitRowCap)
        #expect(early.rows.map(\.lineNumber) == [1, 2])
        #expect(early.rows.allSatisfy { $0.path == files[0].path })

        let smallReply = GrepReply(
            tookUs: 10, complete: true,
            files: [
                FileMatches(path: "/tmp/a.swift", matches: [Match(line: 1, text: "a"), Match(line: 2, text: "b")]),
                FileMatches(path: "/tmp/b.swift", matches: [Match(line: 3, text: "c"), Match(line: 4, text: "d")]),
            ])
        let underCap = SearchWindowRow.lines(from: smallReply, limit: 10)
        #expect(underCap.rows.count == 4)
        #expect(!underCap.hitRowCap)

        let exactCap = SearchWindowRow.lines(from: smallReply, limit: 4)
        #expect(exactCap.rows.count == 4)
        #expect(exactCap.hitRowCap)
    }

    @Test func sortsEveryColumnAscendingDescendingAndBreaksTiesDeterministically() {
        let a = SearchWindowRow(item: .file(Hit(path: "/b/zeta.txt", kind: "file", size: 100, mtime: 300, score: 10)))
        let b = SearchWindowRow(item: .file(Hit(path: "/a/alpha.md", kind: "file", size: 500, mtime: 100, score: 90)))
        let dir = SearchWindowRow(item: .file(Hit(path: "/c/mid", kind: "dir", size: 0, mtime: 200, score: 50)))
        let rows = [a, b, dir]

        var dirToggle = SortDirection.ascending
        dirToggle.toggle()
        #expect(dirToggle == .descending)
        dirToggle.toggle()
        #expect(dirToggle == .ascending)

        #expect(
            SearchWindowRow.sort(rows, by: SearchWindowSort(column: .relevance, direction: .descending)).map(\.id) == [b.id, dir.id, a.id])
        #expect(SearchWindowRow.sort(rows, by: SearchWindowSort(column: .name, direction: .ascending)).map(\.id) == [b.id, dir.id, a.id])
        #expect(SearchWindowRow.sort(rows, by: SearchWindowSort(column: .name, direction: .descending)).map(\.id) == [a.id, dir.id, b.id])
        #expect(SearchWindowRow.sort(rows, by: SearchWindowSort(column: .folder, direction: .ascending)).map(\.id) == [b.id, a.id, dir.id])
        #expect(SearchWindowRow.sort(rows, by: SearchWindowSort(column: .size, direction: .ascending)).map(\.id) == [dir.id, a.id, b.id])
        #expect(SearchWindowRow.sort(rows, by: SearchWindowSort(column: .size, direction: .descending)).map(\.id) == [b.id, a.id, dir.id])
        #expect(SearchWindowRow.sort(rows, by: SearchWindowSort(column: .kind, direction: .ascending)).map(\.id) == [dir.id, b.id, a.id])
        #expect(
            SearchWindowRow.sort(rows, by: SearchWindowSort(column: .modified, direction: .descending)).map(\.id) == [a.id, dir.id, b.id])

        // Tie-breaker by line number on same path.
        let l1 = SearchWindowRow(item: .line(path: "/p/a.swift", match: Match(line: 20, text: "b")))
        let l2 = SearchWindowRow(item: .line(path: "/p/a.swift", match: Match(line: 5, text: "a")))
        #expect(SearchWindowRow.sort([l1, l2], by: .defaultSort).map(\.lineNumber) == [5, 20])
    }

    @Test func sortsNaturalNamesIdenticalStringTiesAndLargeSharedDataset() {
        // Natural-number ordering on .name.
        let f10 = SearchWindowRow(item: .file(Hit(path: "/dir/file10.txt", kind: "file", size: 10, mtime: 10, score: 1)))
        let f2 = SearchWindowRow(item: .file(Hit(path: "/dir/file2.txt", kind: "file", size: 20, mtime: 20, score: 1)))
        #expect(
            SearchWindowRow.sort([f10, f2], by: SearchWindowSort(column: .name, direction: .ascending)).map(\.rawName)
                == ["file2.txt", "file10.txt"])
        #expect(
            SearchWindowRow.sort([f2, f10], by: SearchWindowSort(column: .name, direction: .descending)).map(\.rawName)
                == ["file10.txt", "file2.txt"])

        // Canonically equivalent NFC vs NFD strings must still follow localizedStandardCompare (NSForcedOrderingSearch).
        let nfc = SearchWindowRow(item: .file(Hit(path: "/a/caf\u{00E9}.txt", kind: "file", size: 1, mtime: 1, score: 1)))
        let nfd = SearchWindowRow(item: .file(Hit(path: "/z/cafe\u{0301}.txt", kind: "file", size: 1, mtime: 1, score: 1)))
        let expectedUnicodeAsc =
            nfc.rawName.localizedStandardCompare(nfd.rawName) == .orderedAscending ? [nfc.id, nfd.id] : [nfd.id, nfc.id]
        #expect(
            SearchWindowRow.sort([nfc, nfd], by: SearchWindowSort(column: .name, direction: .ascending)).map(\.id) == expectedUnicodeAsc)
        #expect(
            SearchWindowRow.sort([nfc, nfd], by: SearchWindowSort(column: .name, direction: .descending)).map(\.id)
                == expectedUnicodeAsc.reversed())

        // Equal-folder and equal-kind ties fall back to path ascending (both directions) and lineNumber ascending.
        let sameFolderB = SearchWindowRow(item: .file(Hit(path: "/shared/b.txt", kind: "file", size: 1, mtime: 1, score: 1)))
        let sameFolderA20 = SearchWindowRow(item: .line(path: "/shared/a.txt", match: Match(line: 20, text: "b")))
        let sameFolderA5 = SearchWindowRow(item: .line(path: "/shared/a.txt", match: Match(line: 5, text: "a")))
        let folderRows = [sameFolderB, sameFolderA20, sameFolderA5]
        let expectedTieIDs = [sameFolderA5.id, sameFolderA20.id, sameFolderB.id]
        for direction in [SortDirection.ascending, .descending] {
            #expect(
                SearchWindowRow.sort(folderRows, by: SearchWindowSort(column: .folder, direction: direction)).map(\.id) == expectedTieIDs)
        }

        let kindZ = SearchWindowRow(item: .file(Hit(path: "/z/one.txt", kind: "file", size: 1, mtime: 1, score: 1)))
        let kindA12 = SearchWindowRow(item: .line(path: "/a/two.txt", match: Match(line: 12, text: "b")))
        let kindA3 = SearchWindowRow(item: .line(path: "/a/two.txt", match: Match(line: 3, text: "a")))
        let kindRows = [kindZ, kindA12, kindA3]
        let expectedKindIDs = [kindA3.id, kindA12.id, kindZ.id]
        for direction in [SortDirection.ascending, .descending] {
            #expect(SearchWindowRow.sort(kindRows, by: SearchWindowSort(column: .kind, direction: direction)).map(\.id) == expectedKindIDs)
        }

        // 1,000-row dataset sharing a few folders and extensions sorts deterministically and monotonically.
        let folders = ["/root/alpha", "/root/beta", "/root/gamma", "/root/delta"]
        let exts = ["swift", "txt", "md", "json"]
        let dataset: [SearchWindowRow] = (0..<1000).map { i in
            let idx = (i * 37 + 13) % 1000
            let folder = folders[idx % folders.count]
            let ext = exts[(idx / folders.count) % exts.count]
            let path = "\(folder)/item\((idx / 16) % 15).\(ext)"
            if idx < 240 {
                return SearchWindowRow(
                    item: .file(Hit(path: path, kind: "file", size: UInt64(idx), mtime: Int64(idx), score: Int32(idx))))
            }
            return SearchWindowRow(item: .line(path: path, match: Match(line: idx + 1, text: "line \(idx)")))
        }

        for column in [SearchWindowColumn.folder, .kind, .name] {
            for direction in [SortDirection.ascending, .descending] {
                let spec = SearchWindowSort(column: column, direction: direction)
                let sorted1 = SearchWindowRow.sort(dataset, by: spec)
                let sorted2 = SearchWindowRow.sort(dataset.reversed(), by: spec)
                #expect(sorted1.count == 1000)
                #expect(sorted1.map(\.id) == sorted2.map(\.id))

                for pair in zip(sorted1, sorted1.dropFirst()) {
                    let key: (SearchWindowRow) -> String = { row in
                        switch column {
                        case .folder: row.rawFolder
                        case .kind: row.kindLabel
                        case .name: row.rawName
                        default: fatalError("unexpected column")
                        }
                    }
                    let cmp = key(pair.0).localizedStandardCompare(key(pair.1))
                    if cmp == .orderedSame {
                        if pair.0.path != pair.1.path {
                            #expect(pair.0.path < pair.1.path)
                        } else {
                            #expect((pair.0.lineNumber ?? 0) <= (pair.1.lineNumber ?? 0))
                        }
                    } else if direction == .ascending {
                        #expect(cmp == .orderedAscending)
                    } else {
                        #expect(cmp == .orderedDescending)
                    }
                }
            }
        }
    }

    @Test func statusSummariesHandleCountsCapsAndSelections() {
        #expect(SearchWindowStatus.resultSummary(count: 0, hitCap: false) == "0 results")
        #expect(SearchWindowStatus.resultSummary(count: 1, hitCap: false) == "1 result")
        #expect(SearchWindowStatus.resultSummary(count: 42, hitCap: false) == "42 results")
        #expect(SearchWindowStatus.resultSummary(count: 1000, hitCap: true) == "\(1000.formatted()) results (limit reached)")

        #expect(SearchWindowStatus.selectionSummary(selected: []) == nil)
        let f = SearchWindowRow(item: .file(Hit(path: "/a.txt", kind: "file", size: 2000, mtime: 1, score: 1)))
        let d = SearchWindowRow(item: .file(Hit(path: "/dir", kind: "dir", size: 0, mtime: 1, score: 1)))
        #expect(SearchWindowStatus.selectionSummary(selected: [f])?.contains("1 selected") == true)
        #expect(SearchWindowStatus.selectionSummary(selected: [d]) == "1 selected")
    }
}

@Suite struct SavedSearchStoreTests {
    private func freshStore() -> (SavedSearchStore, String) {
        let suite = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("mt.fsearchkit.tests.saved.\(UUID().uuidString)").path
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return (SavedSearchStore(defaults: defaults), suite)
    }

    private func cleanup(_ suite: String) {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(atPath: suite + ".plist")
    }

    @Test func builtInPresetsAndCrudLifecycle() {
        #expect(SavedSearch.builtInPresets.count == 5)
        #expect(SavedSearch.builtInPresets.allSatisfy { $0.isBuiltIn })

        let (store, suite) = freshStore()
        defer { cleanup(suite) }

        #expect(store.load().isEmpty)
        let added = store.add(SavedSearch(name: "  Swift TODOs  ", query: "TODO", mode: .content))
        #expect(added.count == 1)
        #expect(added[0].name == "Swift TODOs")
        #expect(!added[0].isBuiltIn)

        // Blank name ignored on add and rename.
        #expect(store.add(SavedSearch(name: "   ")).count == 1)
        #expect(store.rename(id: added[0].id, to: "   ")[0].name == "Swift TODOs")

        let renamed = store.rename(id: added[0].id, to: "Renamed")
        #expect(renamed[0].name == "Renamed")
        #expect(store.load()[0].name == "Renamed")

        // Built-in items are not persisted by save().
        store.save(SavedSearch.builtInPresets + renamed)
        #expect(store.load().count == 1)

        #expect(store.delete(id: added[0].id).isEmpty)
        store.clear()
        #expect(store.load().isEmpty)

        // Corrupt JSON returns empty safely.
        UserDefaults(suiteName: suite)!.set(Data("not-json".utf8), forKey: SavedSearchStore.storageKey)
        #expect(store.load().isEmpty)
    }

    @Test func concurrentAddPersistsEverySavedSearch() async {
        let (store, suite) = freshStore()
        defer { cleanup(suite) }

        let count = 20
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<count {
                group.addTask {
                    store.add(SavedSearch(name: "Search-\(i)", query: "q\(i)"))
                }
            }
        }
        let persisted = store.load()
        #expect(persisted.count == count)
        #expect(Set(persisted.map(\.name)) == Set((0..<count).map { "Search-\($0)" }))
    }
}

@Suite @MainActor struct SearchWindowModelTests {
    private final class StubBackend: SearchBackend, @unchecked Sendable {
        struct State {
            var searches: [(String, Int)] = []
            var greps: [(String, String, GrepMode)] = []
            var onSearch: @Sendable (String, Int) async throws -> SearchReply = { _, _ in SearchReply(tookUs: 100, hits: []) }
            var onGrep: @Sendable (String, String, GrepMode) async throws -> GrepReply = { _, _, _ in GrepReply(tookUs: 200, files: []) }
        }
        let state = Mutex(State())

        func search(_ query: String, limit: Int) async throws -> SearchReply {
            let fn = state.withLock { s -> @Sendable (String, Int) async throws -> SearchReply in
                s.searches.append((query, limit))
                return s.onSearch
            }
            return try await fn(query, limit)
        }

        func grep(q: String, pattern: String, mode: GrepMode) async throws -> GrepReply {
            let fn = state.withLock { s -> @Sendable (String, String, GrepMode) async throws -> GrepReply in
                s.greps.append((q, pattern, mode))
                return s.onGrep
            }
            return try await fn(q, pattern, mode)
        }

        func status() async throws -> DaemonStatus { DaemonStatus(entries: 0) }
        func ping() async throws {}
    }

    @Test func refreshesSortsManagesChipsAndSnapshots() async {
        let backend = StubBackend()
        backend.state.withLock { s in
            s.onSearch = { _, _ in
                SearchReply(
                    tookUs: 500,
                    hits: [
                        Hit(path: "/p/b.txt", kind: "file", size: 10, mtime: 100, score: 100),
                        Hit(path: "/p/a.txt", kind: "file", size: 90, mtime: 200, score: 50),
                    ])
            }
        }
        let model = SearchWindowModel(names: backend, content: backend)
        var logged: [SearchModel.LogEntry] = []
        var settled: [SearchPhase] = []
        model.onSearched = { logged.append($0) }
        model.onSettled = { settled.append($0) }

        #expect(model.pageRequest.query.isEmpty)
        await model.refresh()
        #expect(model.phase == .idle && model.rows.isEmpty)

        let chip = SearchFilterChip(kind: .ext, value: "txt")
        model.addChip(chip)
        model.addChip(chip)  // deduped
        #expect(model.chips.count == 1)
        model.toggleChip(chip)
        #expect(model.chips.isEmpty)
        model.toggleChip(chip)
        #expect(model.chips.count == 1)

        model.query = "report"
        #expect(model.pageRequest.query == "ext:txt report")
        await model.refresh()
        #expect(model.phase == .results)
        #expect(model.rows.map(\.rawName) == ["b.txt", "a.txt"])
        #expect(model.lastTookUs == 500)
        #expect(model.lastRoundTripMs != nil)
        #expect(!model.hitCap)
        #expect(logged.count == 1 && settled == [.results])

        // Re-sorting happens immediately in memory without re-querying.
        let searchesBeforeSort = backend.state.withLock { $0.searches.count }
        model.sort = SearchWindowSort(column: .name, direction: .ascending)
        #expect(model.rows.map(\.rawName) == ["a.txt", "b.txt"])
        #expect(backend.state.withLock { $0.searches.count } == searchesBeforeSort)

        // Snapshot & apply saved search.
        let snap = model.snapshot(name: "Reports")
        model.clearFilters()
        #expect(model.chips.isEmpty && !model.options.hasAnyOption)
        model.apply(snap)
        #expect(model.query == "report" && model.chips == [chip] && model.sort.column == .name)
    }

    @Test func handlesHalfTypedFiltersContentModeAccentsAndErrors() async {
        let backend = StubBackend()
        backend.state.withLock { s in
            s.onSearch = { q, _ in
                SearchReply(tookUs: 100, hits: [Hit(path: "/p/\(q).txt", kind: "file", size: 1, mtime: 1, score: 10)])
            }
            s.onGrep = { _, _, _ in
                GrepReply(
                    tookUs: 300, complete: false,
                    files: [FileMatches(path: "/p/main.swift", matches: [Match(line: 7, text: "let x = 1")])])
            }
        }
        let model = SearchWindowModel(names: backend, content: backend)

        // Initial half-typed clears.
        model.query = "size:"
        await model.refresh()
        #expect(model.phase == .idle && model.rows.isEmpty)

        // Extending a settled query with a half-typed filter keeps previous rows.
        model.query = "alpha"
        await model.refresh()
        #expect(model.rows.count == 1)
        model.query = "alpha size:"
        await model.refresh()
        #expect(model.rows.count == 1)

        // Optimistic row removal drops trashed paths immediately without waiting on FSEvents.
        model.removeRows(matchingPaths: ["/p/alpha.txt"])
        #expect(model.rows.isEmpty)
        model.removeRows(matchingPaths: [])

        // Cancelled in-flight search followed by a half-typed filter must NOT stay stranded in .loading.
        let slow = StubBackend()
        let (started, startedCont) = AsyncStream.makeStream(of: Void.self)
        slow.state.withLock { s in
            s.onSearch = { _, _ in
                startedCont.yield()
                try await Task.sleep(for: .seconds(30))
                return SearchReply(tookUs: 50, hits: [])
            }
        }
        let slowModel = SearchWindowModel(names: slow, content: slow)
        slowModel.query = "alpha"
        let inFlight = Task { await slowModel.refresh() }
        var startedIt = started.makeAsyncIterator()
        _ = await startedIt.next()
        #expect(slowModel.phase == .loading)
        inFlight.cancel()
        await inFlight.value
        slowModel.query = "alpha size:"
        await slowModel.refresh()
        #expect(slowModel.phase == .idle)

        // Accented query searches both NFC & NFD forms and merges.
        model.query = "caf\u{00E9}"
        await model.refresh()
        #expect(backend.state.withLock { $0.searches.count } >= 3)

        // Content mode reports incomplete reply as hitCap.
        model.mode = .content
        model.query = "let"
        #expect(model.pageRequest.mode == .content)
        await model.refresh()
        #expect(model.phase == .results && model.hitCap && model.rows.first?.lineNumber == 7)

        // Indexing, DaemonError, and generic errors map cleanly.
        model.mode = .names
        model.query = "err"
        backend.state.withLock { $0.onSearch = { _, _ in throw DaemonError.indexing("building") } }
        await model.refresh()
        #expect(model.phase == .indexing)

        backend.state.withLock { $0.onSearch = { _, _ in throw DaemonError.disconnected } }
        await model.refresh()
        #expect(model.phase == .failed(.disconnected))

        struct CustomErr: Error {}
        backend.state.withLock { $0.onSearch = { _, _ in throw CustomErr() } }
        await model.refresh()
        if case .failed(.badReply) = model.phase {} else { Issue.record("expected badReply, got \(model.phase)") }
    }

    @Test func newerRefreshCancelsStaleInFlightSearch() async {
        let backend = StubBackend()
        let (started, startedCont) = AsyncStream.makeStream(of: Void.self)
        backend.state.withLock { s in
            s.onSearch = { q, _ in
                if q == "slow" {
                    startedCont.yield()
                    try await Task.sleep(for: .seconds(30))
                }
                return SearchReply(tookUs: 50, hits: [Hit(path: "/p/\(q).txt", kind: "file", size: 1, mtime: 1, score: 1)])
            }
        }
        let model = SearchWindowModel(names: backend, content: backend)
        model.query = "slow"
        let first = Task { await model.refresh() }
        var startedIt = started.makeAsyncIterator()
        _ = await startedIt.next()
        model.query = "fast"
        await model.refresh()
        await first.value
        #expect(model.rows.map(\.rawName) == ["fast.txt"])
    }

    @Test(.enabled(if: RealDaemon.binary != nil, "Vendor/fsearch not built"))
    func matchTogglesWorkEndToEndAgainstRealDaemon() async throws {
        let daemon = try RealDaemon(files: [
            "Alpha/Target.swift": "let Target = 1\nlet target = 2\nlet TargetMore = 3\n",
            "Beta/target.swift": "let target = 2\n",
            "Beta/TargetExtra.swift": "let Target = 4\n",
        ])
        defer { withExtendedLifetime(daemon) {} }
        let names = DaemonClient(socketPath: daemon.socketPath, timeout: 5)
        let content = DaemonClient(socketPath: daemon.socketPath, timeout: 5)
        var ready = false
        for _ in 0..<100 {
            if let s = try? await names.status(), s.entries >= 5, s.contentDocs >= 3, s.contentPending == 0 {
                ready = true
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(ready, "RealDaemon failed to index fixture files")

        let model = SearchWindowModel(names: names, content: content)

        // Match Case + Whole Word on names: matches only "Target.swift", not "target.swift" or "TargetExtra.swift".
        model.query = "Target"
        model.options = SearchMatchOptions(matchCase: true, wholeWord: true)
        await model.refresh()
        #expect(model.rows.map(\.rawName) == ["Target.swift"])

        // Search in Path: matches only inside Alpha/.
        model.query = "Alpha/Target"
        model.options = SearchMatchOptions(matchCase: true, searchInPath: true)
        await model.refresh()
        #expect(model.rows.count == 1)
        #expect(model.rows[0].path.contains("/Alpha/Target.swift"))

        // Inside Files + Match Case + Whole Word: matches line 1 ("let Target = 1") and Alpha/TargetExtra line 1, not "target" or "TargetMore".
        model.mode = .content
        model.query = "Target"
        model.options = SearchMatchOptions(matchCase: true, wholeWord: true)
        model.chips = [SearchFilterChip(kind: .ext, value: "swift")]
        await model.refresh()
        #expect(model.rows.count == 2)
        #expect(model.rows.allSatisfy { $0.matchText?.contains("Target = ") == true })
    }

    @Test func grepModesInjectDefaultLimitAndFlagHitCapAtFileLimit() async {
        let backend = StubBackend()
        let model = SearchWindowModel(names: backend, content: backend)

        model.mode = .content
        model.query = "needle"
        #expect(model.pageRequest.limit == 1000)
        await model.refresh()

        model.mode = .symbols
        model.query = "SearchModel"
        #expect(model.pageRequest.limit == 1000)
        await model.refresh()

        let recordedGreps = backend.state.withLock { $0.greps }
        #expect(recordedGreps.count == 2)
        #expect(recordedGreps[0].0 == "limit:1000")
        #expect(recordedGreps[0].2 == .literal)
        #expect(recordedGreps[1].0 == "limit:1000")
        #expect(recordedGreps[1].2 == .symbol)

        backend.state.withLock { s in
            s.greps.removeAll()
            s.onGrep = { _, _, _ in
                let files = (0..<19).map { i in
                    FileMatches(path: "/p/f\(i).swift", matches: [Match(line: 1, text: "needle")])
                }
                return GrepReply(tookUs: 100, complete: true, files: files)
            }
        }
        model.mode = .content
        model.query = "needle limit:20"
        #expect(model.pageRequest.limit == 20)
        await model.refresh()
        let underCapGreps = backend.state.withLock { $0.greps }
        #expect(underCapGreps.last?.0 == "limit:20")
        #expect(!underCapGreps.last!.0.contains("limit:1000"))
        #expect(model.rows.count == 19)
        #expect(!model.hitCap)

        backend.state.withLock { s in
            s.onGrep = { _, _, _ in
                let files = (0..<20).map { i in
                    FileMatches(path: "/p/f\(i).swift", matches: [Match(line: 1, text: "needle")])
                }
                return GrepReply(tookUs: 100, complete: true, files: files)
            }
        }
        await model.refresh()
        #expect(model.rows.count == 20)
        #expect(model.hitCap)
    }

    @Test(.enabled(if: RealDaemon.binary != nil, "Vendor/fsearch not built"))
    func grepExceeds50FileDaemonDefaultAndFlagsExplicitLimitHitCapAgainstRealDaemon() async throws {
        var files: [String: String] = [:]
        for i in 0..<60 {
            files["f\(i).txt"] = "shared_needle_token\n"
        }
        let daemon = try RealDaemon(files: files)
        defer { withExtendedLifetime(daemon) {} }
        let names = DaemonClient(socketPath: daemon.socketPath, timeout: 5)
        let content = DaemonClient(socketPath: daemon.socketPath, timeout: 5)
        var ready = false
        for _ in 0..<100 {
            if let s = try? await names.status(), s.entries >= 60, s.contentDocs >= 60, s.contentPending == 0 {
                ready = true
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(ready, "RealDaemon failed to index 60 fixture files")

        let model = SearchWindowModel(names: names, content: content)
        model.mode = .content
        model.query = "shared_needle_token"
        await model.refresh()
        #expect(model.rows.count == 60)
        #expect(!model.hitCap)

        model.query = "shared_needle_token limit:10"
        await model.refresh()
        #expect(model.rows.count == 10)
        #expect(model.hitCap)
    }

    @Test func activeInFlightSearchFollowedByHalfTypedFilterFinishesAndCancelledClearsBeforeUnwind() async {
        // Active (non-cancelled) in-flight search followed by half-typed filter lets it finish and publish .results.
        let gate1 = ContinuationGate()
        let (started1, started1Cont) = AsyncStream.makeStream(of: Void.self)
        let activeBackend = StubBackend()
        activeBackend.state.withLock { s in
            s.onSearch = { _, _ in
                started1Cont.yield()
                await gate1.wait()
                return SearchReply(tookUs: 9, hits: [Hit(path: "/p/alpha.txt", kind: "file", size: 1, mtime: 1, score: 1)])
            }
        }
        let activeModel = SearchWindowModel(names: activeBackend, content: activeBackend)
        activeModel.query = "alpha"
        let first = Task { await activeModel.refresh() }
        var it1 = started1.makeAsyncIterator()
        _ = await it1.next()
        #expect(activeModel.phase == .loading)

        activeModel.query = "alpha size:"
        await activeModel.refresh()
        #expect(activeModel.phase == .loading)
        gate1.release()
        await first.value
        #expect(activeModel.phase == .results)
        #expect(activeModel.rows.map(\.rawName) == ["alpha.txt"])

        // Cancelled search before unwind followed by half-typed filter clears .loading to .idle.
        let gate2 = ContinuationGate()
        let (started2, started2Cont) = AsyncStream.makeStream(of: Void.self)
        let cancelledBackend = StubBackend()
        cancelledBackend.state.withLock { s in
            s.onSearch = { _, _ in
                started2Cont.yield()
                await gate2.wait()
                try Task.checkCancellation()
                return SearchReply(tookUs: 1, hits: [])
            }
        }
        let cancelledModel = SearchWindowModel(names: cancelledBackend, content: cancelledBackend)
        cancelledModel.query = "alpha"
        let second = Task { await cancelledModel.refresh() }
        var it2 = started2.makeAsyncIterator()
        _ = await it2.next()
        #expect(cancelledModel.phase == .loading)
        second.cancel()
        cancelledModel.query = "alpha size:"
        await cancelledModel.refresh()
        #expect(cancelledModel.phase == .idle && cancelledModel.rows.isEmpty)
        gate2.release()
        await second.value
        #expect(cancelledModel.phase == .idle && cancelledModel.rows.isEmpty)
    }

    @Test func multiTermMatchTogglesFilterHitsViaClientFilter() async {
        let backend = StubBackend()
        backend.state.withLock { s in
            s.onSearch = { _, _ in
                SearchReply(
                    tookUs: 25,
                    hits: [
                        Hit(path: "/repo/Foo Bar.txt", kind: "file", size: 1, mtime: 1, score: 10),
                        Hit(path: "/repo/foo bar.txt", kind: "file", size: 1, mtime: 1, score: 9),
                        Hit(path: "/repo/Foo_Bar.txt", kind: "file", size: 1, mtime: 1, score: 8),
                        Hit(path: "/repo/Foo Bar2.txt", kind: "file", size: 1, mtime: 1, score: 7),
                        Hit(path: "/repo/FooBar.txt", kind: "file", size: 1, mtime: 1, score: 6),
                    ])
            }
        }
        let model = SearchWindowModel(names: backend, content: backend)
        model.query = "Foo Bar"
        model.options = SearchMatchOptions(matchCase: true, wholeWord: true)
        await model.refresh()
        #expect(model.phase == .results)
        #expect(model.rows.map(\.rawName) == ["Foo Bar.txt"])
    }

    @Test(.enabled(if: RealDaemon.binary != nil, "Vendor/fsearch not built"))
    func wholeWordNonWordTermsWorkEndToEndAgainstRealDaemon() async throws {
        let daemon = try RealDaemon(files: [
            ".env": "SECRET=1\n",
            "foo.env": "SECRET=2\n",
            ".gitignore": "build/\n",
            "my.gitignore": "dist/\n",
            "c++ guide.pdf": "pdf",
            "c++20.pdf": "pdf",
            "notes.swift": "#define FOO 1\n@MainActor final class A {}\n// c++ reference\n// .env file\n",
            "other.swift": "#define2 FOO 1\n@MainActorHelper final class B {}\n// c++20 reference\n// foo.env file\n",
        ])
        defer { withExtendedLifetime(daemon) {} }
        let names = DaemonClient(socketPath: daemon.socketPath, timeout: 5)
        let content = DaemonClient(socketPath: daemon.socketPath, timeout: 5)
        var ready = false
        for _ in 0..<100 {
            if let s = try? await names.status(), s.entries >= 8, s.contentDocs >= 2, s.contentPending == 0 {
                ready = true
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(ready, "RealDaemon failed to index fixture files")

        let model = SearchWindowModel(names: names, content: content)
        model.options = SearchMatchOptions(wholeWord: true)

        model.query = ".env"
        await model.refresh()
        #expect(model.rows.map(\.rawName) == [".env"])

        model.query = ".gitignore"
        await model.refresh()
        #expect(model.rows.map(\.rawName) == [".gitignore"])

        model.query = "c++"
        await model.refresh()
        #expect(model.rows.map(\.rawName) == ["c++ guide.pdf"])

        model.mode = .content
        model.query = "@MainActor"
        model.options = SearchMatchOptions(matchCase: true, wholeWord: true)
        await model.refresh()
        #expect(model.rows.map(\.rawName) == ["notes.swift"])

        model.query = "#define"
        model.options = SearchMatchOptions(wholeWord: true)
        await model.refresh()
        #expect(model.rows.map(\.rawName) == ["notes.swift"])

        model.query = "c++"
        model.options = SearchMatchOptions(wholeWord: true)
        await model.refresh()
        #expect(model.rows.map(\.rawName) == ["notes.swift"])

        model.query = ".env"
        model.options = SearchMatchOptions(wholeWord: true)
        await model.refresh()
        #expect(model.rows.map(\.rawName) == ["notes.swift"])
    }

    @Test func midFlightSortChangeReSortsCompletedResults() async {
        let gate = ContinuationGate()
        let (started, startedCont) = AsyncStream.makeStream(of: Void.self)
        let backend = StubBackend()
        backend.state.withLock { s in
            s.onSearch = { _, _ in
                startedCont.yield()
                await gate.wait()
                return SearchReply(
                    tookUs: 75,
                    hits: [
                        Hit(path: "/p/zeta.txt", kind: "file", size: 10, mtime: 100, score: 100),
                        Hit(path: "/p/alpha.txt", kind: "file", size: 50, mtime: 200, score: 50),
                        Hit(path: "/p/mid.txt", kind: "file", size: 30, mtime: 150, score: 75),
                    ])
            }
        }
        let model = SearchWindowModel(names: backend, content: backend)
        model.query = "test"
        #expect(model.sort == .defaultSort)

        let task = Task { await model.refresh() }
        var it = started.makeAsyncIterator()
        _ = await it.next()
        #expect(model.phase == .loading)

        // Change sort while the search is executing off the main actor.
        model.sort = SearchWindowSort(column: .name, direction: .ascending)
        gate.release()
        await task.value

        #expect(model.phase == .results)
        #expect(model.rows.map(\.rawName) == ["alpha.txt", "mid.txt", "zeta.txt"])

        // Subsequent normal search with non-default sort preserves the configured sort.
        let fastBackend = StubBackend()
        fastBackend.state.withLock { s in
            s.onSearch = { _, _ in
                SearchReply(
                    tookUs: 25,
                    hits: [
                        Hit(path: "/p/zeta.txt", kind: "file", size: 10, mtime: 100, score: 100),
                        Hit(path: "/p/alpha.txt", kind: "file", size: 50, mtime: 200, score: 50),
                    ])
            }
        }
        let sortedModel = SearchWindowModel(names: fastBackend, content: fastBackend)
        sortedModel.sort = SearchWindowSort(column: .size, direction: .descending)
        sortedModel.query = "fast"
        await sortedModel.refresh()
        #expect(sortedModel.phase == .results)
        #expect(sortedModel.rows.map(\.rawName) == ["alpha.txt", "zeta.txt"])
    }
}

private final class ContinuationGate: @unchecked Sendable {
    private let lock = NSLock()
    private var cont: CheckedContinuation<Void, Never>?
    private var released = false

    func wait() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let resumeNow = lock.withLock { () -> Bool in
                if released { return true }
                cont = c
                return false
            }
            if resumeNow { c.resume() }
        }
    }

    func release() {
        let c = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            released = true
            defer { cont = nil }
            return cont
        }
        c?.resume()
    }
}
