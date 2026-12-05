//
//  CodexDetails.swift
//  Agent Bridge menu-bar app
//
//  Per-task detail from `agent-bridge codex status --json` for the dashboard's
//  Codex page. Parsed from the SAME bytes as `CodexSummary` (the menu's
//  numeric summary) in StatusStore, so both always describe one snapshot.
//
//  Source of truth for the shape: `buildStatusSnapshot()` in
//  codex-channel/src/status.js. Decoded here (allowlist, like the log reader):
//    channelVersion, service.{running, leaseVersion, staleLease,
//    leaseUnreadable, teardownPoisoned},
//    bindings[].{alias, target, enabled, pendingInbox, staged, rolloutFound,
//                rolloutMtime, updatedAt, policy.{steering, sandbox,
//                approvalPolicy}, resumeRetry.{phase, attempts, retryAt,
//                classifiedState, unreadable}},
//    unboundAliasDirs[].{alias, pending}, deadLetterCount.
//  Never decoded: threadId, cwd (workspace folder), lease/poison paths,
//  `teardownPoison` contents, `leaseError`, resumeRetry `detail`/`key`/`error`
//  (error text), pid.
//
//  Aliases are shown: they are the names the user's own Codex tasks are
//  addressed by (`codex/<alias>`), cleaned like device names.
//

import Foundation

struct CodexDetails: Equatable, Sendable {
    struct Binding: Equatable, Identifiable, Sendable {
        enum Sandbox: Equatable, Sendable { case readOnly, workspaceWrite, fullAccess }
        enum Approvals: Equatable, Sendable { case never, onRequest, untrusted }

        var id: String { alias }
        let alias: String
        /// `codex/<alias>`; falls back to that form when the field is missing.
        let target: String
        let enabled: Bool
        let waiting: Int
        let staged: Int
        /// nil when the snapshot didn't say (older receiver).
        let threadFound: Bool?
        /// Modification time of the task's saved thread: its last activity.
        let threadLastActive: Date?
        let bindingUpdatedAt: Date?
        let steering: Bool?
        let sandbox: Sandbox?
        let approvals: Approvals?
        let retry: Retry?
    }

    /// The service's back-off after failing to open a task (resume-retry.js).
    struct Retry: Equatable, Sendable {
        enum Phase: Equatable, Sendable { case backoff, cooldown, unknown }
        enum Cause: Equatable, Sendable { case threadNotFound, codexUnsupported, ownershipConflict, sessionError, other }

        let phase: Phase
        let attempts: Int?
        let retryAt: Date?
        let cause: Cause?
        /// The retry record exists but couldn't be read by the receiver.
        let unreadable: Bool
    }

    struct UnboundInbox: Equatable, Identifiable, Sendable {
        var id: String { alias }
        let alias: String
        let waiting: Int
    }

    enum Service: Equatable, Sendable {
        case running
        /// A lease file exists but its owner isn't alive; next start takes over.
        case staleLease
        case notRunning
        case blockedByTeardown
        case blockedByUnreadableLease
    }

    /// Rows we build at most; the rest become a count.
    static let maxBindings = 200

    let receiverVersion: String?
    let serviceVersion: String?
    let service: Service
    let bindings: [Binding]
    let hiddenBindingCount: Int
    let unbound: [UnboundInbox]
    let deadLetters: Int

    /// The running service reports a different version than the installed
    /// receiver (it refreshes itself on the next `codex service ensure`).
    var serviceVersionDiffers: Bool {
        guard service == .running, let receiverVersion, let serviceVersion else { return false }
        return receiverVersion != serviceVersion
    }

    static func parse(_ data: Data) -> CodexDetails? {
        guard let wire = try? JSONDecoder().decode(DetailsWire.self, from: data) else { return nil }
        let dates = ISODates()

        let service: Service
        if wire.service.teardownPoisoned == true {
            service = .blockedByTeardown
        } else if wire.service.leaseUnreadable == true {
            service = .blockedByUnreadableLease
        } else if wire.service.running == true {
            service = .running
        } else if wire.service.staleLease == true {
            service = .staleLease
        } else {
            service = .notRunning
        }

        var bindings: [Binding] = []
        for entry in wire.bindings {
            // A binding without a valid alias can't be named or addressed;
            // it still counts towards the menu's numbers via CodexSummary.
            guard let alias = Validate.alias(entry.alias) else { continue }
            bindings.append(Binding(
                alias: alias,
                target: Validate.target(entry.target) ?? "codex/\(alias)",
                enabled: entry.enabled ?? true,
                waiting: max(0, entry.pendingInbox ?? 0),
                staged: max(0, entry.staged ?? 0),
                threadFound: entry.rolloutFound,
                threadLastActive: entry.rolloutMtime.flatMap(dates.parse),
                bindingUpdatedAt: entry.updatedAt.flatMap(dates.parse),
                steering: entry.policy?.steering,
                sandbox: {
                    switch entry.policy?.sandbox {
                    case "read-only": return .readOnly
                    case "workspace-write": return .workspaceWrite
                    case "danger-full-access": return .fullAccess
                    default: return nil
                    }
                }(),
                approvals: {
                    switch entry.policy?.approvalPolicy {
                    case "never": return .never
                    case "on-request": return .onRequest
                    case "untrusted": return .untrusted
                    default: return nil
                    }
                }(),
                retry: entry.resumeRetry.map { retry in
                    Retry(
                        phase: {
                            switch retry.phase {
                            case "backoff": return .backoff
                            case "cooldown": return .cooldown
                            default: return .unknown
                            }
                        }(),
                        attempts: Validate.int(retry.attempts, in: 0...1_000_000_000),
                        // retryAt is epoch milliseconds.
                        retryAt: retry.retryAt.flatMap { ms in
                            ms.isFinite && ms > 0 && ms < 32_503_680_000_000 ? Date(timeIntervalSince1970: ms / 1000) : nil
                        },
                        cause: retry.classifiedState.map {
                            switch $0 {
                            case "thread_not_found": return .threadNotFound
                            case "codex_unsupported": return .codexUnsupported
                            case "ownership_conflict": return .ownershipConflict
                            case "session_error": return .sessionError
                            default: return .other
                            }
                        },
                        unreadable: retry.unreadable == true
                    )
                }
            ))
        }

        let unbound = (wire.unboundAliasDirs ?? []).compactMap { entry -> UnboundInbox? in
            guard let alias = Validate.alias(entry.alias), let pending = entry.pending, pending > 0 else { return nil }
            return UnboundInbox(alias: alias, waiting: pending)
        }

        return CodexDetails(
            receiverVersion: AppIdentity.cleanVersion(wire.channelVersion),
            serviceVersion: AppIdentity.cleanVersion(wire.service.leaseVersion),
            service: service,
            bindings: Array(bindings.prefix(maxBindings)),
            hiddenBindingCount: max(0, bindings.count - maxBindings),
            unbound: Array(unbound.prefix(maxBindings)),
            deadLetters: max(0, wire.deadLetterCount ?? 0)
        )
    }
}

// MARK: - Wire (allowlist)

private struct DetailsWire: Decodable {
    struct Service: Decodable {
        let running: Bool?
        let leaseVersion: String?
        let staleLease: Bool?
        let leaseUnreadable: Bool?
        let teardownPoisoned: Bool?

        private enum CodingKeys: String, CodingKey { case running, leaseVersion, staleLease, leaseUnreadable, teardownPoisoned }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            running = try? c.decodeIfPresent(Bool.self, forKey: .running)
            leaseVersion = try? c.decodeIfPresent(String.self, forKey: .leaseVersion)
            staleLease = try? c.decodeIfPresent(Bool.self, forKey: .staleLease)
            leaseUnreadable = try? c.decodeIfPresent(Bool.self, forKey: .leaseUnreadable)
            teardownPoisoned = try? c.decodeIfPresent(Bool.self, forKey: .teardownPoisoned)
        }
    }

    struct Policy: Decodable {
        let steering: Bool?
        let sandbox: String?
        let approvalPolicy: String?

        private enum CodingKeys: String, CodingKey { case steering, sandbox, approvalPolicy }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            steering = try? c.decodeIfPresent(Bool.self, forKey: .steering)
            sandbox = try? c.decodeIfPresent(String.self, forKey: .sandbox)
            approvalPolicy = try? c.decodeIfPresent(String.self, forKey: .approvalPolicy)
        }
    }

    /// `detail`, `key` and `error` are free text and are not declared.
    struct ResumeRetry: Decodable {
        let phase: String?
        let attempts: Double?
        let retryAt: Double?
        let classifiedState: String?
        let unreadable: Bool?

        private enum CodingKeys: String, CodingKey { case phase, attempts, retryAt, classifiedState, unreadable }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            phase = try? c.decodeIfPresent(String.self, forKey: .phase)
            attempts = try? c.decodeIfPresent(Double.self, forKey: .attempts)
            retryAt = try? c.decodeIfPresent(Double.self, forKey: .retryAt)
            classifiedState = try? c.decodeIfPresent(String.self, forKey: .classifiedState)
            unreadable = try? c.decodeIfPresent(Bool.self, forKey: .unreadable)
        }
    }

    /// `threadId` and `cwd` are deliberately not declared.
    struct Binding: Decodable {
        let alias: String?
        let target: String?
        let enabled: Bool?
        let pendingInbox: Int?
        let staged: Int?
        let rolloutFound: Bool?
        let rolloutMtime: String?
        let updatedAt: String?
        let policy: Policy?
        let resumeRetry: ResumeRetry?

        private enum CodingKeys: String, CodingKey {
            case alias, target, enabled, pendingInbox, staged, rolloutFound, rolloutMtime, updatedAt, policy, resumeRetry
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            alias = try? c.decodeIfPresent(String.self, forKey: .alias)
            target = try? c.decodeIfPresent(String.self, forKey: .target)
            enabled = try? c.decodeIfPresent(Bool.self, forKey: .enabled)
            pendingInbox = try? c.decodeIfPresent(Int.self, forKey: .pendingInbox)
            staged = try? c.decodeIfPresent(Int.self, forKey: .staged)
            rolloutFound = try? c.decodeIfPresent(Bool.self, forKey: .rolloutFound)
            rolloutMtime = try? c.decodeIfPresent(String.self, forKey: .rolloutMtime)
            updatedAt = try? c.decodeIfPresent(String.self, forKey: .updatedAt)
            policy = try? c.decodeIfPresent(Policy.self, forKey: .policy)
            resumeRetry = try? c.decodeIfPresent(ResumeRetry.self, forKey: .resumeRetry)
        }
    }

    struct Unbound: Decodable {
        let alias: String?
        let pending: Int?

        private enum CodingKeys: String, CodingKey { case alias, pending }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            alias = try? c.decodeIfPresent(String.self, forKey: .alias)
            pending = try? c.decodeIfPresent(Int.self, forKey: .pending)
        }
    }

    // `service` and `bindings` are required, exactly as for CodexSummary, so
    // contract drift shows as "unexpected output" rather than empty rows.
    let channelVersion: String?
    let service: Service
    let bindings: [Binding]
    let unboundAliasDirs: [Unbound]?
    let deadLetterCount: Int?

    private enum CodingKeys: String, CodingKey { case channelVersion, service, bindings, unboundAliasDirs, deadLetterCount }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        channelVersion = try? c.decodeIfPresent(String.self, forKey: .channelVersion)
        service = try c.decode(Service.self, forKey: .service)
        bindings = try c.decode([Binding].self, forKey: .bindings)
        unboundAliasDirs = try? c.decodeIfPresent([Unbound].self, forKey: .unboundAliasDirs)
        deadLetterCount = try? c.decodeIfPresent(Int.self, forKey: .deadLetterCount)
    }
}

/// ISO-8601 dates from the Codex snapshot (`toISOString()` always has
/// fractional seconds; the plain form is accepted too).
private struct ISODates {
    private let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private let plain = ISO8601DateFormatter()

    func parse(_ text: String) -> Date? {
        guard text.count <= 40 else { return nil }
        return fractional.date(from: text) ?? plain.date(from: text)
    }
}
