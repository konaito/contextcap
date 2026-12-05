// 過去の不具合: 文書の検索例が ocr.sqlite の形式に合っていなかった
//
// e1a0c4b（lp/site/skills.md・skill.md）と 2eb1c23（README.md）: schema 2（PR #17）で shots_fts を
// なくした後も、AI 向けの skills.md が shots_fts を引く例のままだった。書いてあるとおりに打つと
// "no such table: shots_fts" で落ちる。lines_fts と line_runs を通す形に直した。
import Foundation
import PropertyBased
import Testing
@testable import ContextCap

/// リポジトリの根（このファイルは macos/Tests/ContextCapTests/ にある）
private let repoRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()

/// 文書に載っている `sqlite3 -readonly <db> "<SQL>"` の SQL を全部取り出す
func documentedQueries(_ relativePath: String) throws -> [String] {
    let text = try String(contentsOf: repoRoot.appendingPathComponent(relativePath), encoding: .utf8)
    let pattern = try NSRegularExpression(
        pattern: #"sqlite3 -readonly \S+ \\\n\s*"((?:[^"\\]|\\.)*)""#)
    return pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { m in
        String(text[Range(m.range(at: 1), in: text)!]).replacingOccurrences(of: #"\""#, with: "\"")
    }
}

/// 例の検索語を差し替える。FTS の句（'"..."'）と、2 文字以下の走査の語（like '%...%'）の 2 か所
func substitute(_ sql: String, term: String) -> String {
    var out = sql
    if let r = out.range(of: #"match '"[^"']*"'"#, options: .regularExpression) {
        out.replaceSubrange(r, with: "match '\"\(term)\"'")
    }
    if let r = out.range(of: #"like '%[^']*%'"#, options: .regularExpression) {
        out.replaceSubrange(r, with: "like '%\(term)%'")
    }
    return out
}

/// ASCII の大文字小文字を入れ替える。日本語はそのまま
func swapAsciiCase(_ s: String) -> String {
    String(s.map { ch in
        guard ch.isASCII, ch.isLetter else { return ch }
        return ch.isUppercase ? Character(ch.lowercased()) : Character(ch.uppercased())
    })
}

private let documents = ["lp/site/skills.md", "lp/site/skill.md", "README.md"]

/// 検索語の候補。どの画面にも偶然は出ない綴り
private let termGen = Gen.lowercaseLetter.string(of: 4...8).map { "zq\($0)" }
/// 2 文字以下の語。ASCII の英字は header・body・line・footer に出ない字だけを使う
private let shortTermGen = Gen<String?>.element(of: ["会議", "予定", "請求", "資料", "Qx", "ZJ", "wK", "q"]).map { $0! }

@Suite struct DocumentedSQLPropertyTests {

    @Test func documentsContainSearchExamples() throws {
        for doc in documents {
            #expect(!(try documentedQueries(doc)).isEmpty, "\(doc) に sqlite3 の例が無い")
        }
    }

    /// 任意の画面の集まりで、文書の検索例は「語を含む行がある ok の画面」をちょうど返す。
    /// 語は本文と大文字小文字を入れ替えて引く。どちらの例も ASCII の大文字小文字を区別しないこと（#39）も見る。
    /// 検索の形をとらない例（直近 10 分、時間帯）も、いまの形式でエラーなく流れる
    @Test func documentedSearchesFindExactlyTheFramesWithTheTerm() async throws {
        await propertyCheck(
            count: 30,
            input: termGen, shortTermGen,
            zip(Gen.int(in: 0...3), Gen.int(in: 0...2), Gen.bool(0.8)).array(of: 1...15)
        ) { term, shortTerm, frames in
            let tmp = TempDir()
            let now = Date()
            // 画面ごとに (語を入れる位置, 本文の種類, ok か)。位置 0 は語を入れない
            var expectedLong = Set<String>(), expectedShort = Set<String>()
            do {
                let store = OCRStore(url: tmp.database)!
                for (i, frame) in frames.enumerated() {
                    let url = writeCapture(root: tmp.captures, date: now.addingTimeInterval(-Double(i) * 5 - 30))
                    var lines = ["header \(frame.1)", "body line \(frame.1)", "footer"]
                    if frame.0 > 0 { lines[frame.0 - 1] += " \(term) \(shortTerm)" }
                    let ok = frame.2
                    store.insert(ocrRow(for: url, status: ok ? "ok" : "failed",
                                        text: ok ? lines.joined(separator: "\n") : ""))
                    if ok && frame.0 > 0 {
                        let key = "\(url.deletingLastPathComponent().lastPathComponent)/\(CaptureFile.baseName(of: url))"
                        expectedLong.insert(key)
                        expectedShort.insert(key)
                    }
                }
            }
            for doc in documents {
                var checked = 0, shortChecked = 0
                for sql in try documentedQueries(doc) {
                    let isPhrase = sql.contains("lines_fts match")
                    let isShort = sql.contains("like '%")
                    let rows = try query(tmp.database,
                                         substitute(sql, term: swapAsciiCase(isShort ? shortTerm : term)))
                    guard (isPhrase || isShort), sql.hasPrefix("select day, base") else { continue }
                    let got = Set(rows.map { "\($0[0]!)/\($0[1]!)" })
                    #expect(got == (isShort ? expectedShort : expectedLong), "\(doc): \(sql)")
                    checked += 1
                    if isShort { shortChecked += 1 }
                }
                #expect(checked > 0, "\(doc) に語で引く例が無い")
                // AI 向けの skills.md・skill.md には 2 文字以下の例がある。差し替えの正規表現が外れて黙って飛ばさないように
                if doc != "README.md" { #expect(shortChecked > 0, "\(doc) で 2 文字以下の例を確かめていない") }
            }
        }
    }
}
