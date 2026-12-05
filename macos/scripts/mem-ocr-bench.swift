// OCRIndexer の backlog 消化だけを走らせ、phys_footprint の推移とピークを測る。撮影もメニューも無い。
//
//   swiftc -O -parse-as-library Sources/ContextCap/{OCRIndexer,OCRStore,OCRLayout,OCRFailureStreak,CaptureFile}.swift \
//     scripts/mem-ocr-bench.swift -o /tmp/mem-ocr-bench
//   /tmp/mem-ocr-bench <jpg の木（YYYY-MM-DD/*.jpg）> <空の作業ディレクトリ>
//
// 作業ディレクトリに新しい ocr.sqlite を作り、木の jpg を全部 backlog として OCR する（reconcile と同じ経路）。
// 出力: 1 秒ごとの「経過秒,footprint(MB),残り枚数（jpg の数 − frames の行数）」と、最後に「peak_mb,frames,failed,秒」
import Darwin
import Foundation
import SQLite3

func vmInfo() -> task_vm_info_data_t {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    precondition(kr == KERN_SUCCESS)
    return info
}

func scalar(_ db: URL, _ sql: String) -> Int {
    var h: OpaquePointer?, s: OpaquePointer?
    guard sqlite3_open_v2(db.path, &h, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return -1 }
    defer { sqlite3_close(h) }
    guard sqlite3_prepare_v2(h, sql, -1, &s, nil) == SQLITE_OK else { return -1 }
    defer { sqlite3_finalize(s) }
    return sqlite3_step(s) == SQLITE_ROW ? Int(sqlite3_column_int64(s, 0)) : -1
}

@main
struct Bench {
    static func main() {
        let args = CommandLine.arguments
        guard args.count == 3 else { print("usage: mem-ocr-bench <root> <workdir>"); exit(2) }
        let root = URL(fileURLWithPath: args[1])
        let db = URL(fileURLWithPath: args[2]).appendingPathComponent("ocr.sqlite")
        let total = FileManager.default.enumerator(atPath: root.path)?
            .compactMap { $0 as? String }.filter { $0.hasSuffix(".jpg") }.count ?? 0
        let indexer = OCRIndexer(databaseURL: db)
        let t0 = Date()
        indexer.reconcile(root: root)
        Thread.sleep(forTimeInterval: 1)
        // 全部の jpg の行が書かれたら終わり（OCRIndexer は待ちの枚数を外に出さない）
        while true {
            let done = max(0, scalar(db, "SELECT count(*) FROM frames;"))
            guard done < total else { break }
            let t = Int(Date().timeIntervalSince(t0))
            print(String(format: "%d,%.1f,%d", t, Double(vmInfo().phys_footprint) / 1_048_576, total - done))
            fflush(stdout)
            Thread.sleep(forTimeInterval: 1)
        }
        withExtendedLifetime(indexer) {}
        let info = vmInfo()
        print(String(format: "peak_mb=%.1f end_mb=%.1f frames=%d failed=%d secs=%d",
                     Double(info.ledger_phys_footprint_peak) / 1_048_576,
                     Double(info.phys_footprint) / 1_048_576,
                     scalar(db, "SELECT count(*) FROM frames;"),
                     scalar(db, "SELECT count(*) FROM frames WHERE status = 'failed';"),
                     Int(Date().timeIntervalSince(t0))))
    }
}
