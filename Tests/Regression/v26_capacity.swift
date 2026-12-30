// Memory-layer microbenchmark. Compile with the module sources to exercise
// internal scoring and confirmation APIs. Run from the repository root:
//
// mkdir -p build
// swift build -c release --target KeyboardCore
// xcrun swiftc -swift-version 6 -O -whole-module-optimization -num-threads 3 \
//   -I .build/release .build/release/KeyboardCore.o Sources/KeyboardPinyin/*.swift \
//   Tests/Regression/v26_capacity.swift -o build/v26-capacity
// build/v26-capacity
//
// Uses synthetic terms, no public embedding model or IMK, no real user files.
// Times include generated string construction. Flush and initial fill are
// outside the timed regions, asynchronous file writes may overlap them.
import Foundation
import KeyboardCore

@main
struct CapacityBenchmark {
    static func main() throws {
        let files = FileManager.default
        print("pass\toperation\tsamples\tp50_us\tp95_us\tp99_us\tmax_us")
        for pass in 1...3 {
            let root = files.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            try files.createDirectory(at: root, withIntermediateDirectories: false,
                                      attributes: [.posixPermissions: 0o700])
            defer { try? files.removeItem(at: root) }
            run(pass: pass, directory: root)
        }
    }

    private static func run(pass: Int, directory: URL) {
        let topic = OnlineAdaptation(url: directory.appending(path: "topic.json"))
        let spelling = LearningStore(url: directory.appending(path: "spelling.json"))
        let memory = ContinuationMemory()
        let context = "出差准备旅行坐飞机去"
        func suffix(_ i: Int) -> String { String(Unicode.Scalar(0x4e00 + i)!) }
        func term(_ i: Int) -> String { "词" + suffix(i) }
        func code(_ i: Int) -> String {
            let bytes = [i / 676, (i / 26) % 26, i % 26].map { UInt8(97 + $0) }
            return String(decoding: bytes, as: UTF8.self)
        }
        for i in 0..<TopicProfiles.capacity {
            for _ in 0..<2 { _ = topic.learn(text: term(i), after: context) }
        }
        topic.flush()
        for i in 0..<LearningStore.capacity { spelling.record(input: code(i), text: term(i)) }
        spelling.flush()
        for i in 0..<ContinuationMemory.capacity { memory.record(after: suffix(i), text: "提交") }

        let samples = 2_048
        func measure(_ name: String, operation: (Int) -> Void) {
            var times = [Double]()
            times.reserveCapacity(samples)
            for i in 0..<samples {
                let start = DispatchTime.now().uptimeNanoseconds
                operation(i)
                times.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000)
            }
            times.sort()
            let stats = [50, 95, 99].map { times[samples * $0 / 100] } + [times[samples - 1]]
            print(([String(pass), name, String(samples)] + stats.map { String($0) }).joined(separator: "\t"))
        }
        let words = (0..<32).map { Candidate(term($0), consumed: 2) }
        var consumed = 0
        measure("rerank32") { _ in
            var row = words
            topic.rerank(&row, length: 2, after: context)
            consumed += row[0].consumed
        }
        precondition(consumed == 2 * samples)
        measure("topic_update") { i in
            _ = topic.learn(text: term(i % TopicProfiles.capacity), after: context)
        }
        measure("spelling_insert") { i in
            spelling.record(input: code(LearningStore.capacity + i), text: term(i))
        }
        measure("suffix_insert") { i in
            memory.record(after: suffix(ContinuationMemory.capacity + i), text: "打字")
        }
        topic.flush()
        spelling.flush()
    }
}
