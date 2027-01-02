import Darwin
import Foundation
import os

/// What the last run did, for a real Apple TV whose log cannot be read: the
/// memory there was, and what became of each page, by its place on the shelf.
/// Figures only — never a title, an address, an account or a token.
struct ShelfTrace: Sendable {
    /// Why a page is not the full one.
    enum Reason: String, Sendable { case memory, download, time, write, name }

    enum Page: Equatable, Sendable {
        case waiting
        case reused
        /// Being drawn: what the file still says after a kill.
        case drawing(width: Int)
        case composed(width: Int, milliseconds: Int)
        /// The extension's page: found by it (`nil`), or all there is after the
        /// app failed to make the full one.
        case draft(Reason?)
        /// Its text without its picture, or without its logo.
        case plain(Reason)
        case missing(Reason)

        var text: String {
            switch self {
            case .waiting: "waiting"
            case .reused: "reused"
            case .drawing(let width): "drawing \(width)"
            case .composed(let width, let milliseconds): "composed \(width) \(milliseconds)ms"
            case .draft(let reason): reason.map { "draft \($0.rawValue)" } ?? "draft"
            case .plain(let reason): "plain \(reason.rawValue)"
            case .missing(let reason): "missing \(reason.rawValue)"
            }
        }
    }

    /// In megabytes. `available` + `footprint` is the limit the system sets,
    /// which Apple does not publish; `available` is 0 where there is none.
    struct Memory: Equatable, Sendable {
        var available = 0, footprint = 0, peak = 0

        static var now: Self {
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
            let result = withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
                }
            }
            let megabyte = 1_048_576
            return Self(
                available: os_proc_available_memory() / megabyte,
                footprint: result == KERN_SUCCESS ? Int(info.phys_footprint) / megabyte : 0,
                peak: result == KERN_SUCCESS ? Int(info.ledger_phys_footprint_peak) / megabyte : 0
            )
        }

        var text: String { "available \(available) footprint \(footprint) peak \(peak)" }
    }

    /// `extension` or `app`.
    let composer: String
    let version: String
    let start: Date
    var interruptions = 0
    var before = Memory()
    var after = Memory()
    var milliseconds = 0
    var isFinished = false
    var pages: [Page] = []

    /// Whether some page was not there yet. Does not change as they are made.
    var hadPagesToMake: Bool { pages.contains { ![.reused, .draft(nil), .missing(.name)].contains($0) } }

    var text: String {
        func count(_ isCounted: (Page) -> Bool) -> Int { pages.count(where: isCounted) }
        let composed = count { if case .composed = $0 { true } else { false } }
        let drafts = count { if case .draft = $0 { true } else { false } }
        let plain = count { if case .plain = $0 { true } else { false } }
        return ([
            "version \(version)",
            "start \(start.formatted(.iso8601))",
            "finished \(isFinished ? 1 : 0) after \(milliseconds)ms",
            "interruptions \(interruptions)",
            "MB before: \(before.text)",
            "MB after: \(after.text)",
            "pages wanted \(pages.count) reused \(count { $0 == .reused }) draft \(drafts) composed \(composed) plain \(plain)"
        ] + pages.enumerated().map { "\($0 + 1) \($1.text)" }).joined(separator: "\n") + "\n"
    }
}
