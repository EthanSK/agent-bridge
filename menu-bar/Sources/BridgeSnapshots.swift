//
//  BridgeSnapshots.swift
//  Agent Bridge menu-bar app
//
//  Turns the CLI's JSON output into small, display-ready value types.
//
//  Two contracts are parsed here:
//
//  1. `agent-bridge status --json` (devices). Contract agreed with Codex:
//       {"localName":"This Mac",
//        "devices":[{"name":"Peer","reachability":"reachable|unreachable|error",
//                    "transport":"lan|internet","latencyMs":24}]}
//     `latencyMs` is optional/null. Exit 0 means a valid snapshot, including
//     peers that are unreachable, so "unreachable" here is a real answer,
//     whereas a non-zero exit is a failure of the check itself.
//
//  2. `agent-bridge codex status --json` (Codex inbox). Source of truth for
//     the shape is `buildStatusSnapshot()` in codex-channel/src/status.js.
//     That snapshot contains private details (task aliases, thread ids,
//     working folders, lease paths, retry error text). We only declare and
//     decode the numeric/boolean fields we summarise, so none of the private
//     strings ever become Swift values, and the raw bytes are dropped as soon
//     as parsing returns.
//
//  Parsing is lenient about optional fields (one odd value shouldn't blank the
//  whole menu) but strict about the top-level shape, so contract drift shows
//  up as "returned something unexpected" rather than as fake zeros.
//

import Foundation

// MARK: - Devices

struct DeviceSnapshot: Equatable {
    struct Device: Equatable {
        enum Reachability: Equatable {
            case reachable
            /// The probe ran and the peer didn't answer (offline, asleep, wrong network).
            case unreachable
            /// The probe itself failed for this peer (auth, unexpected exit).
            case error
            /// A value this build doesn't recognise (newer CLI).
            case unknown
        }

        enum Transport: Equatable {
            /// `lan` in the contract.
            case localNetwork
            /// `internet` in the contract (Tailscale / `internet_host`).
            case internet
        }

        let name: String
        let reachability: Reachability
        let transport: Transport?
        let latencyMs: Int?
    }

    /// Upper bound on rows we build. The native menu scrolls, but a runaway
    /// list shouldn't make the menu unusable; extra peers become a
    /// "N more not shown" row.
    static let maxDevices = 50

    /// The bridge's own name for this Mac, when the CLI reports one.
    let localName: String?
    let devices: [Device]
    /// Peers beyond `maxDevices` that were dropped from `devices`.
    let hiddenDeviceCount: Int

    static func parse(_ data: Data) -> DeviceSnapshot? {
        guard let wire = try? JSONDecoder().decode(DeviceStatusWire.self, from: data) else {
            return nil
        }
        let all = wire.devices.map { entry -> Device in
            Device(
                name: DisplayText.clean(entry.name) ?? Copy.unnamedDevice,
                reachability: Self.reachability(from: entry.reachability),
                transport: Self.transport(from: entry.transport),
                latencyMs: Self.latency(from: entry.latencyMs)
            )
        }
        return DeviceSnapshot(
            localName: DisplayText.clean(wire.localName),
            devices: Array(all.prefix(maxDevices)),
            hiddenDeviceCount: max(0, all.count - maxDevices)
        )
    }

    private static func reachability(from raw: String?) -> Device.Reachability {
        switch raw?.lowercased() {
        case "reachable": return .reachable
        case "unreachable": return .unreachable
        case "error": return .error
        default: return .unknown
        }
    }

    private static func transport(from raw: String?) -> Device.Transport? {
        switch raw?.lowercased() {
        case "lan": return .localNetwork
        case "internet": return .internet
        default: return nil
        }
    }

    /// Accepts any finite, non-negative number below an hour; anything else is
    /// treated as "no latency" rather than risking an Int conversion trap.
    private static func latency(from raw: Double?) -> Int? {
        guard let raw, raw.isFinite, raw >= 0, raw < 3_600_000 else { return nil }
        return Int(raw.rounded())
    }
}

/// Wire shape of `status --json`. `devices` is required (no list means this
/// isn't our contract); every per-device field is optional and decoded with
/// `try?` so a single malformed value only blanks that one field.
private struct DeviceStatusWire: Decodable {
    let localName: String?
    let devices: [DeviceWire]

    private enum CodingKeys: String, CodingKey { case localName, devices }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        localName = try? container.decodeIfPresent(String.self, forKey: .localName)
        devices = try container.decode([DeviceWire].self, forKey: .devices)
    }
}

private struct DeviceWire: Decodable {
    let name: String?
    let reachability: String?
    let transport: String?
    let latencyMs: Double?

    private enum CodingKeys: String, CodingKey { case name, reachability, transport, latencyMs }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try? container.decodeIfPresent(String.self, forKey: .name)
        reachability = try? container.decodeIfPresent(String.self, forKey: .reachability)
        transport = try? container.decodeIfPresent(String.self, forKey: .transport)
        // JSON integers decode fine as Double.
        latencyMs = try? container.decodeIfPresent(Double.self, forKey: .latencyMs)
    }
}

// MARK: - Codex inbox

/// Privacy-safe numeric summary of `codex status --json`.
struct CodexSummary: Equatable {
    enum Service: Equatable {
        /// Fresh daemon lease: the push service is delivering.
        case running
        /// No live daemon (no lease, or a stale one).
        case notRunning
        /// Startup is fenced (`teardownPoisoned`) or the lease file is
        /// unreadable. Needs a human; `agent-bridge codex doctor` explains.
        case blocked
    }

    /// Codex tasks bound to the bridge (`bindings.length`).
    let connectedTasks: Int
    /// Bound tasks with `enabled: false`.
    let pausedTasks: Int
    /// Messages waiting in bound tasks' inboxes (sum of `pendingInbox`).
    let waiting: Int
    /// Messages claimed for delivery but not yet acknowledged (sum of `staged`).
    let staged: Int
    /// Retry-exhausted messages in inbox/.failed/.exhausted (`deadLetterCount`).
    let deadLetters: Int
    /// Messages addressed to aliases with no binding (sum of `unboundAliasDirs[].pending`).
    let waitingForUnconnectedTasks: Int
    /// Enabled tasks whose Codex thread file can't be found (`rolloutFound: false`).
    let tasksNotFound: Int
    /// Tasks with a resume back-off record (`resumeRetry` present): the
    /// service failed to open the task and is waiting before trying again.
    let tasksRetrying: Int
    let service: Service

    var enabledTasks: Int { max(0, connectedTasks - pausedTasks) }

    var totalWaiting: Int { Counting.sum([waiting, waitingForUnconnectedTasks]) }

    var hasDeliveryProblems: Bool {
        waitingForUnconnectedTasks > 0 || tasksNotFound > 0 || tasksRetrying > 0
    }

    static func parse(_ data: Data) -> CodexSummary? {
        guard let wire = try? JSONDecoder().decode(CodexStatusWire.self, from: data) else {
            return nil
        }
        let bindings = wire.bindings
        let enabled = bindings.filter { $0.enabled ?? true }

        let service: Service
        if wire.service.teardownPoisoned == true || wire.service.leaseUnreadable == true {
            service = .blocked
        } else if wire.service.running == true {
            service = .running
        } else {
            service = .notRunning
        }

        return CodexSummary(
            connectedTasks: bindings.count,
            pausedTasks: bindings.count - enabled.count,
            waiting: Counting.sum(bindings.map { $0.pendingInbox ?? 0 }),
            staged: Counting.sum(bindings.map { $0.staged ?? 0 }),
            deadLetters: max(0, wire.deadLetterCount ?? 0),
            waitingForUnconnectedTasks: Counting.sum((wire.unboundAliasDirs ?? []).map { $0.pending ?? 0 }),
            // Only enabled tasks count: a paused task with a missing thread
            // isn't blocking any delivery right now.
            tasksNotFound: enabled.filter { $0.rolloutFound == false }.count,
            tasksRetrying: bindings.filter { $0.resumeRetry != nil }.count,
            service: service
        )
    }
}

/// Only the fields we summarise. Everything else in the snapshot (aliases,
/// thread ids, cwd, policy, lease paths, retry `detail` text) is never
/// declared, so it is skipped by the decoder.
private struct CodexStatusWire: Decodable {
    struct Service: Decodable {
        let running: Bool?
        let leaseUnreadable: Bool?
        let teardownPoisoned: Bool?
    }

    struct Binding: Decodable {
        let enabled: Bool?
        let pendingInbox: Int?
        let staged: Int?
        let rolloutFound: Bool?
        /// `null` when the task isn't backing off, otherwise an object. Only
        /// its presence matters, so no fields are decoded from it.
        let resumeRetry: PresenceMarker?
    }

    struct UnboundAliasDir: Decodable {
        let pending: Int?
    }

    /// Decodes successfully from any JSON value and keeps nothing.
    struct PresenceMarker: Decodable {
        init(from decoder: Decoder) throws {}
    }

    // `service` and `bindings` are always present in a real snapshot; requiring
    // them is what turns contract drift into `.invalidOutput`.
    let service: Service
    let bindings: [Binding]
    let unboundAliasDirs: [UnboundAliasDir]?
    let deadLetterCount: Int?
}

// MARK: - Helpers

enum Counting {
    /// Sum of non-negative counts that saturates instead of trapping, so an
    /// absurd value in the JSON can't crash the app on overflow.
    static func sum(_ values: [Int]) -> Int {
        var total = 0
        for value in values where value > 0 {
            let (next, overflow) = total.addingReportingOverflow(value)
            total = overflow ? Int.max : next
        }
        return total
    }
}

enum DisplayText {
    /// Makes an externally supplied name safe to put in a menu row.
    ///
    /// Peer names come from the user's own bridge config, but they're still
    /// arbitrary text: drop control characters (a newline would break the
    /// two-line row layout) and bidirectional overrides/isolates (which can
    /// visually disguise one name as another), trim, and cap the length so
    /// one long name can't stretch the whole menu.
    static func clean(_ raw: String?, maxLength: Int = 60) -> String? {
        guard let raw else { return nil }
        let kept = raw.unicodeScalars.filter { scalar in
            if scalar.properties.generalCategory == .control { return false }
            switch scalar.value {
            case 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069:
                return false
            default:
                return true
            }
        }
        var text = String(kept).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.count > maxLength {
            text = String(text.prefix(maxLength - 1)) + "…"
        }
        return text
    }
}
