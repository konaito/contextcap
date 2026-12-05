// ocr.sqlite（schema 2）の不変条件。docs/invariants.md の D 節。
// 実データ ~/ContextCap-analysis/ocr.sqlite は開かない（scripts/invariants/check-data.py が読むだけで見る）。
import Foundation
import PropertyBased
import SQLite3
import Testing
@testable import ContextCap

/// 一時ディレクトリの DB。試験ごとに作って消す
private final class InvDB {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("inv-ocrstore-\(UUID().uuidString)")
    var url: URL { dir.appendingPathComponent("ocr.sqlite") }
    init() { try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: dir) }

    /// 1 列目を文字列で返す（NULL は nil）
    func column(_ sql: String, _ bind: String? = nil) -> [String?] {
        var db: OpaquePointer?
        sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            Issue.record("prepare: \(String(cString: sqlite3_errmsg(db))) \(sql)")
            return []
        }
        defer { sqlite3_finalize(stmt) }
        if let bind { sqlite3_bind_text(stmt, 1, bind, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
        var out: [String?] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append(sqlite3_column_text(stmt, 0).map { String(cString: $0) })
        }
        return out
    }

    func int(_ sql: String) -> Int { Int(column(sql).first.flatMap { $0 } ?? "") ?? -1 }
}

private func invRow(_ i: Int, _ text: String) -> OCRRow {
    let base = String(format: "%06d_000", i)
    return OCRRow(day: "2026-10-22", base: base, gen: 0, ts: Double(i), path: "/x/\(base).jpg",
                  width: 1, height: 1, bytes: 1, text: text,
                  lines: text.isEmpty ? 0 : text.components(separatedBy: "\n").count,
                  conf: 1, ocrMS: 1, status: text.isEmpty ? "empty" : "ok", err: nil)
}

/// 行の語彙。大文字小文字だけ違う行、空行、記号、日本語、同じ行の繰り返しを含める
private let vocabulary = ["", "abc", "Abc", "abcd", "メニュー", "x\"y", "  ", "TypeError: x", "ab"]
private let textGen = Gen.int(in: 0...(vocabulary.count - 1)).map { vocabulary[$0] }.array(of: 1...5).map { $0.joined(separator: "\n") }
/// 前の本文を繰り返す画面が多いので、本文の列は少ない種類から引く
private let textsGen = textGen.array(of: 1...4).array(of: 1...12).map { pool -> [String] in
    pool.flatMap { $0 }
}

@Suite struct InvariantOCRStoreTests {

    /// D1〜D6: 任意の本文の列を insert した後の DB が満たす条件
    @Test func lineRunsAreSoundCompleteAndDisjoint() async {
        var runs = 0
        await propertyCheck(count: 150, input: textsGen) { texts in
            runs += 1
            let db = InvDB()
            do {
                let store = OCRStore(url: db.url)!
                for (i, t) in texts.enumerated() { #expect(store.insert(invRow(i, t))) }
            }
            // D1 健全: 範囲の中のどの本文も、その行を含む
            #expect(db.int("""
                SELECT count(*) FROM line_runs r JOIN texts t ON t.id BETWEEN r.first_text AND r.last_text
                WHERE NOT EXISTS (SELECT 1 FROM json_each(t.line_ids) j WHERE j.value = r.line_id)
                """) == 0)
            // D2 完全: 本文のどの行も、ちょうど 1 つの範囲に入る
            #expect(db.int("""
                SELECT count(*) FROM (SELECT DISTINCT t.id AS tid, j.value AS lid
                                      FROM texts t, json_each(t.line_ids) j) p
                WHERE (SELECT count(*) FROM line_runs r
                       WHERE r.line_id = p.lid AND p.tid BETWEEN r.first_text AND r.last_text) != 1
                """) == 0)
            // D3 範囲は first ≤ last で、同じ行の範囲は重ならない
            #expect(db.int("SELECT count(*) FROM line_runs WHERE first_text > last_text") == 0)
            #expect(db.int("""
                SELECT count(*) FROM line_runs a JOIN line_runs b
                ON a.line_id = b.line_id AND a.first_text < b.first_text AND b.first_text <= a.last_text
                """) == 0)
            // D4 辞書と本文に重複が無い。本文の id は 1 から連番
            #expect(db.int("SELECT count(*) - count(DISTINCT text) FROM lines") == 0)
            #expect(db.int("SELECT count(*) - count(DISTINCT line_ids) FROM texts") == 0)
            #expect(db.int("SELECT count(*) FROM texts") == db.int("SELECT coalesce(max(id), 0) FROM texts"))
            // D5 shots ビューは書いた本文をそのまま返す。空の本文は text_id が NULL
            let back = db.column("SELECT text FROM shots ORDER BY base")
            #expect(back == texts.map { Optional($0) })
            #expect(db.int("SELECT count(*) FROM frames WHERE (text_id IS NULL) != (status = 'empty')") == 0)
            // D6 語の検索は、長さによらず、本文を ASCII の大文字小文字を無視して部分一致で探した結果と同じ。
            // 3 文字以上は lines_fts → line_runs → texts、2 文字以下は lines の走査（#39 で 2 文字以下もそろえた）
            for word in ["abc", "Abc", "abcd", "メニュー", "x\"y", "TypeError", "or: x", "ab", "AB", "bC", "ニ", "Y"] {
                let (ids, value) = word.count >= 3
                    ? (OCRStore.matchingTextIDs, "\"" + word.replacingOccurrences(of: "\"", with: "\"\"") + "\"")
                    : (OCRStore.matchingTextIDsShort, OCRStore.likeEscaped(word))
                let got = Set(db.column("""
                    SELECT base FROM frames WHERE status = 'ok' AND text_id IN (\(ids))
                    """, value).compactMap { $0 })
                let want = Set(texts.enumerated().filter { $0.element.lowercased().contains(word.lowercased()) }
                    .map { String(format: "%06d_000", $0.offset) })
                #expect(got == want, "\(word)")
            }
        }
        #expect(runs == 150)
    }

    /// D6（#39）: 2 文字以下の語も、3 文字以上と同じく ASCII の大文字小文字を区別しない。
    /// 直す前は、3 文字以上は FTS5 trigram で区別せず、2 文字以下は instr で区別していたので、
    /// `ABC` だけの画面が `abc` では当たり `ab` では当たらなかった
    @Test func shortAndLongQueriesFoldAsciiCaseAlike() {
        let db = InvDB()
        do {
            let store = OCRStore(url: db.url)!
            store.insert(invRow(1, "ABC"))
        }
        #expect(db.column("SELECT count(*) FROM (\(OCRStore.matchingTextIDs))", "\"abc\"").first == "1")
        for word in ["ab", "AB", "aB", "Ab", "a", "C"] {
            #expect(db.column("SELECT count(*) FROM (\(OCRStore.matchingTextIDsShort))", word).first == "1", "\(word)")
        }
    }

    /// D6（#39）: 2 文字以下の走査は LIKE なので、`%`・`_`・`\` は `likeEscaped` で文字どおりに引く
    @Test func shortQueriesMatchLikeWildcardsLiterally() {
        let db = InvDB()
        do {
            let store = OCRStore(url: db.url)!
            for (i, text) in ["ab", "100%", "a_b", "x\\y", "AB"].enumerated() { store.insert(invRow(i + 1, text)) }
        }
        func bases(_ word: String) -> Set<String> {
            Set(db.column("""
                SELECT base FROM frames WHERE status = 'ok' AND text_id IN (\(OCRStore.matchingTextIDsShort))
                """, OCRStore.likeEscaped(word)).compactMap { $0 })
        }
        #expect(bases("%") == ["000002_000"])
        #expect(bases("_") == ["000003_000"])
        #expect(bases("a_") == ["000003_000"])
        #expect(bases("\\") == ["000004_000"])
        #expect(bases("Ab") == ["000001_000", "000005_000"])
    }

    /// D6（#39）: アプリの文字の窓の検索（`TextArchive.search`）も、2 文字以下で ASCII の大文字小文字を区別せず、
    /// `%`・`_` を文字どおりに引く。SQL の定数だけでなく、語を渡す経路（`likeEscaped`）まで通す
    @MainActor @Test func textArchiveSearchFoldsAsciiCaseForShortWords() async {
        let db = InvDB()
        do {
            let store = OCRStore(url: db.url)!
            for (i, text) in ["ABC", "a_b", "100%", "xyz"].enumerated() { store.insert(invRow(i + 1, text)) }
        }
        let archive = TextArchive(databaseURL: db.url)
        func texts(_ word: String) async -> Set<String> {
            await withCheckedContinuation { cont in
                archive.search(word) { passages in cont.resume(returning: Set(passages.map(\.text))) }
            }
        }
        #expect(await texts("ab") == ["ABC"])
        #expect(await texts("Ab") == ["ABC"])
        #expect(await texts("_") == ["a_b"])
        #expect(await texts("%") == ["100%"])
        #expect(await texts("abc") == ["ABC"])
    }

    /// D6 の残り（直していない）: SQLite の lower() は ASCII しか畳まない。trigram は Ä やギリシャ文字、
    /// 全角の英字も畳むので、ASCII 以外の大文字小文字は、2 文字以下の語でだけまだ区別する。いまの形を固定する
    @Test func shortQueriesStillDistinguishNonAsciiCase() {
        let db = InvDB()
        do {
            let store = OCRStore(url: db.url)!
            store.insert(invRow(1, "ÄBC ＡＢＣ"))
        }
        #expect(db.column("SELECT count(*) FROM (\(OCRStore.matchingTextIDs))", "\"äbc\"").first == "1")
        #expect(db.column("SELECT count(*) FROM (\(OCRStore.matchingTextIDs))", "\"ａｂｃ\"").first == "1")
        #expect(db.column("SELECT count(*) FROM (\(OCRStore.matchingTextIDsShort))", "äb").first == "0")
        #expect(db.column("SELECT count(*) FROM (\(OCRStore.matchingTextIDsShort))", "ａｂ").first == "0")
    }

    /// D4 の反例（契約の外）: NUL を含む行は sqlite3_bind_text の長さ -1 で NUL の手前までしか入らない。
    /// key は NUL より後ろも含めて計算するので、辞書に同じ text の行が 2 つでき、本文も往復しない。
    /// Vision の出力に NUL は出ないので、撮影の経路では起きない
    @Test func nulInLineBreaksDictionaryUniqueness() {
        let db = InvDB()
        do {
            let store = OCRStore(url: db.url)!
            store.insert(invRow(1, "a\u{0}b"))
            store.insert(invRow(2, "a"))
        }
        #expect(db.int("SELECT count(*) FROM lines WHERE text = 'a'") == 2)
        #expect(db.column("SELECT text FROM shots WHERE base = '000001_000'") == ["a"])
    }
}
