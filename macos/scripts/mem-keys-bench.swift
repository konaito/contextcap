// OCR 済みキーの集合を作るときのメモリを測る。Retention（5 分ごと）と起動時の reconcile が使う。
//
//   swiftc -O -parse-as-library Sources/ContextCap/OCRStore.swift scripts/mem-keys-bench.swift -o /tmp/mem-keys-bench
//   /tmp/mem-keys-bench <ocr.sqlite の複製> <撮影ルート> all|days|check
//
// 本番の DB に書かないよう、`cp -c`（APFS のクローン）で作った複製を渡す。
// all  = 全行のキー（変更前の Retention と reconcile）
// days = 撮影ルートで jpg がある日のキーだけ（変更後）
// check = 撮影ルートの全 jpg で、all と days の「OCR 済みか」の判定が一致するか
// 出力: mode, キー数, 集合を持っている間の phys_footprint の増分(MB), 経過 ms
import Darwin
import Foundation

func footprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    precondition(kr == KERN_SUCCESS)
    return Double(info.phys_footprint) / 1_048_576
}

@main
struct Bench {
    static func main() {
        let args = CommandLine.arguments
        guard args.count == 4, let store = OCRStore(url: URL(fileURLWithPath: args[1])) else {
            print("usage: mem-keys-bench <db> <root> all|days"); exit(2)
        }
        // jpg が 1 枚でもある日だけ。日のディレクトリは gaps.jsonl などが残るので、画像が消えても残る
        let fm = FileManager.default
        let days = Set(((try? fm.contentsOfDirectory(atPath: args[2])) ?? []).filter { day in
            ((try? fm.contentsOfDirectory(atPath: args[2] + "/" + day)) ?? []).contains { $0.hasSuffix(".jpg") }
        })
        if args[3] == "check" {
            // 撮影ルートの全 jpg について、全件のキーと日別のキーで「OCR 済みか」の判定が同じか
            let all = store.existingKeys(excludingFailed: true)
            let byDay = store.existingKeys(excludingFailed: true, days: days)
            var checked = 0, mismatches = 0
            for day in days {
                for name in (try? fm.contentsOfDirectory(atPath: args[2] + "/" + day)) ?? [] where name.hasSuffix(".jpg") {
                    let key = day + "/" + String(name.prefix { $0 != "." })
                    checked += 1
                    if all.contains(key) != byDay.contains(key) { mismatches += 1 }
                }
            }
            print("check,jpg=\(checked),mismatches=\(mismatches)")
            exit(mismatches == 0 ? 0 : 1)
        }
        let before = footprintMB()
        let t0 = Date()
        let keys = args[3] == "all"
            ? store.existingKeys(excludingFailed: true)
            : store.existingKeys(excludingFailed: true, days: days)
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        let after = footprintMB()
        print(String(format: "%@,%d,%.1f,%d", args[3], keys.count, after - before, ms))
        withExtendedLifetime(keys) {}
    }
}
