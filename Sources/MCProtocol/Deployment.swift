import Foundation

/// One GitHub repository and one environment. The workflow release and the
/// application revision are deliberately separate.
public struct DeploymentTarget: Codable, Hashable, Sendable {
    public enum Environment: String, Codable, Hashable, Sendable, CaseIterable {
        case staging, production
    }

    public let repository: String
    public let environment: Environment
    public let tag: String
    public let deploy: String
    public let recover: String
    public let healthHost: String

    public init(repository: String, environment: Environment, tag: String, deploy: String, recover: String, healthHost: String) {
        self.repository = repository
        self.environment = environment
        self.tag = tag
        self.deploy = deploy
        self.recover = recover
        self.healthHost = healthHost
    }

    public var valid: Bool {
        let workflow = /[a-zA-Z0-9][a-zA-Z0-9_-]{0,62}\.ya?ml/
        return repository.wholeMatch(of: /[a-zA-Z0-9][a-zA-Z0-9-]{0,38}\/[a-zA-Z0-9][a-zA-Z0-9._-]{0,99}/) != nil
            && tag.wholeMatch(of: /[a-zA-Z0-9][a-zA-Z0-9._-]{0,62}/) != nil && !tag.contains("..")
            && deploy.wholeMatch(of: workflow) != nil && recover.wholeMatch(of: workflow) != nil
            && deploy.lowercased() != recover.lowercased()
            && healthHost.utf8.count <= 253 && !healthHost.hasSuffix(".local") && !healthHost.hasSuffix(".localhost")
            && healthHost.wholeMatch(of: /(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}/) != nil
    }

    public var summary: String {
        """
        \(repository) · \(environment.rawValue)
        Workflow release \(tag) · deploy \(deploy) · recover \(recover)
        Health https://\(healthHost)/.well-known/octopod-health
        """
    }
}

public struct DeploymentState: Codable, Hashable, Sendable {
    public struct Pin: Codable, Hashable, Sendable {
        public let repository, environment, release, deploy, recover: Int64
        public let commit, deployBlob, recoverBlob, environmentDigest: String

        package init(repository: Int64, environment: Int64, release: Int64, deploy: Int64, recover: Int64,
                     commit: String, deployBlob: String, recoverBlob: String, environmentDigest: String) {
            self.repository = repository
            self.environment = environment
            self.release = release
            self.deploy = deploy
            self.recover = recover
            self.commit = commit
            self.deployBlob = deployBlob
            self.recoverBlob = recoverBlob
            self.environmentDigest = environmentDigest
        }
    }

    public struct Live: Codable, Hashable, Sendable {
        public let repository, environment, revision: String
        public let healthy: Bool
    }

    public enum Status: String, Codable, Hashable, Sendable {
        case waiting = "Waiting for GitHub"
        case uncertain = "Uncertain"
        case succeeded = "Succeeded"
        case failed = "Failed"
    }

    public struct Operation: Codable, Hashable, Sendable {
        public let id: UUID
        public let started: Date
        public let recovering: Bool
        public let revision: String
        public var run: Int64?
        public var status: Status = .uncertain
        public var unverifiedSite: Live?

        package init(recovering: Bool, revision: String, started: Date) {
            id = UUID()
            self.started = started
            self.recovering = recovering
            self.revision = revision
        }

        public var unresolved: Bool { status == .uncertain || status == .waiting }
        public var summary: String {
            let action = recovering ? "Recover" : "Deploy"
            let receipt = run.map { " · GitHub run \($0)" } ?? ""
            var result = "\(action) \(grouped(revision)) · \(status.rawValue)\(receipt)\nOperation \(id)"
            if let site = unverifiedSite {
                result += "\nUnverified site observation \(grouped(site.revision)) · \(site.healthy ? "healthy" : "unhealthy")"
            }
            return result
        }
    }

    public enum Problem: String, Error, Codable, Hashable, Sendable {
        case credentials = "Needs setup. Check this repository’s deployment credential in the Studio Keychain."
        case unavailable = "Check access to the repository, immutable release, environment, workflows, commit and health endpoint."
        case changed = "The target, workflows or live release changed. Nothing was dispatched. Forget the target and inspect again."
        case uncertain = "Inspect the run and live site. Refresh checks evidence only. New dispatches are blocked."
        case failed = "Workflow or health check failed. Review the run and live revision before deciding whether to recover."
    }

    public let target: DeploymentTarget
    public var pin: Pin?
    public var enrolled = false
    public var live: Live?
    public var recovery: String?
    public var operation: Operation?
    public var problem: Problem?

    package init(target: DeploymentTarget) { self.target = target }

    public var summary: String {
        var lines = [enrolled ? "Enrolled" : "Preview", target.summary]
        if let pin {
            lines += ["Repository #\(pin.repository) · environment #\(pin.environment) · release #\(pin.release)",
                      "Workflow commit \(grouped(pin.commit))",
                      "Deploy #\(pin.deploy) · \(grouped(pin.deployBlob))",
                      "Recover #\(pin.recover) · \(grouped(pin.recoverBlob))"]
        }
        if let live {
            lines.append("Last check \(grouped(live.revision)) · \(live.healthy ? "healthy" : "unhealthy")")
        }
        if let recovery { lines.append("Recovery revision \(grouped(recovery))") }
        if let operation { lines.append(operation.summary) }
        if let problem { lines.append(problem.rawValue) }
        return lines.joined(separator: "\n")
    }

    package static func validSHA(_ value: String) -> Bool {
        value.wholeMatch(of: /[a-f0-9]{40}/) != nil
    }
}

/// Keep every digit readable through the private chat's opaque-token filter.
private func grouped(_ value: String) -> String {
    "\(value.prefix(20)) \(value.dropFirst(20))"
}

public enum DeploymentCommand: Codable, Sendable, Hashable {
    case inspect(DeploymentTarget), enroll, forget, deploy(String), recover, refresh

    /// A preview has no authority by itself. The host checks it again against
    /// the authenticated revision before looking up any credential.
    public func confirmation(in state: ManagerState) -> String? {
        let current = state.deployment
        let pending = current?.operation?.unresolved == true
        switch self {
        case .inspect(let target):
            guard target.valid, current?.enrolled != true, state.mode == .active else { return nil }
            return "Inspect this GitHub target and contact its public health endpoint?\n\(target.summary)"
        case .forget:
            guard let current, !pending else { return nil }
            return "Remove this target from Manager? The Studio Keychain entry stays in place.\n\(current.summary)"
        case .refresh:
            guard let current, pending else { return nil }
            return "Check run and health evidence without dispatching?\n\(current.summary)"
        case .enroll, .deploy, .recover:
            guard let current, current.pin != nil, let live = current.live, !pending,
                  state.mode == .active, current.problem != .changed else { return nil }
            if self == .enroll {
                guard !current.enrolled, live.healthy else { return nil }
                return "Trust this workflow pair for this environment? Each run needs your confirmation.\n\(current.summary)"
            }
            guard current.enrolled else { return nil }
            let effect: String
            if case .deploy(let sha) = self {
                guard DeploymentState.validSHA(sha), live.healthy, live.revision != sha,
                      state.authority(.deploy) != .forbidden else { return nil }
                effect = "Deploy \(grouped(sha)) once?\nRecovery would restore \(grouped(live.revision))."
            } else {
                guard let sha = current.recovery, live.revision != sha,
                      state.authority(.recover) != .forbidden else { return nil }
                effect = "Recover to the previously healthy revision \(grouped(sha)) once?"
            }
            return "\(effect)\n\(current.summary)\nThis may interrupt service and incur GitHub or deployment costs."
        }
    }
}
