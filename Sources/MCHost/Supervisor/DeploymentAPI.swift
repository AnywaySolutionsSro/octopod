import CryptoKit
import Foundation
import LocalAuthentication
import MCProtocol
import Security

/// One non-interactive Keychain lookup per operation. The credential never
/// travels with a Manager command or the independent HTTPS health request.
struct DeploymentAPI: Sendable {
    let backend: any KeychainBackend
    let send: @Sendable (URLRequest) async throws -> Data

    func connect(_ target: DeploymentTarget) throws -> GitHubDeployment {
        guard target.valid, LogRedaction.redact(target.summary) == target.summary else { throw ManagerIssue.invalid }
        let context = LAContext()
        context.interactionNotAllowed = true
        let (status, data) = backend.copyData([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "app.missioncontrol.deployment",
            kSecAttrAccount as String: target.repository,
            kSecAttrSynchronizable as String: false,
            kSecReturnData as String: true,
            kSecUseAuthenticationContext as String: context
        ])
        guard status == errSecSuccess, let data, let key = String(data: data, encoding: .utf8),
              key.wholeMatch(of: /[a-zA-Z0-9_]{1,512}/) != nil else { throw DeploymentState.Problem.credentials }
        return GitHubDeployment(target: target, key: key, send: send)
    }

    static func https(_ request: URLRequest, configuration config: URLSessionConfiguration = URLSessionExchanger.makeConfiguration()) async throws -> Data {
        config.timeoutIntervalForResource = 20
        let session = URLSession(configuration: config, delegate: URLSessionExchanger.NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw DeploymentState.Problem.unavailable }
        var result = Data()
        for try await byte in bytes {
            guard result.count < 1_048_576 else { throw DeploymentState.Problem.unavailable }
            result.append(byte)
        }
        return result
    }
}

struct GitHubDeployment: Sendable {
    typealias Problem = DeploymentState.Problem
    typealias Pin = DeploymentState.Pin
    let target: DeploymentTarget
    let key: String
    let send: @Sendable (URLRequest) async throws -> Data

    private struct Repository: Decodable { let id: Int64; let full_name: String }
    private struct Environment: Decodable { let id: Int64; let name: String }
    private struct Release: Decodable { let id: Int64; let tag_name: String; let immutable: Bool }
    private struct Object: Decodable { let type, sha: String }
    private struct Ref: Decodable { let object: Object }
    private struct Workflow: Decodable { let id: Int64; let path, state: String }
    private struct Commit: Decodable { let sha: String }
    private struct Receipt: Decodable { let workflow_run_id: Int64 }
    private struct Runs: Decodable {
        let total_count: Int
        let workflow_runs: [Run]
    }

    struct Run: Decodable {
        struct Origin: Decodable { let id: Int64 }
        let repository: Origin
        let id, workflow_id, run_attempt: Int64
        let event, display_title, head_sha, status: String
        let conclusion: String?
    }

    private func makeRequest(to endpoint: String, timeout: TimeInterval) throws -> URLRequest {
        guard let url = URL(string: endpoint) else { throw Problem.unavailable }
        return URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: timeout)
    }

    private func github(_ path: String, body: Data? = nil) async throws -> Data {
        var request = try makeRequest(to: "https://api.github.com/repos/\(target.repository)\(path)", timeout: 12)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2026-03-10", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        return try await send(request)
    }

    private func get<T: Decodable>(_ path: String, as type: T.Type) async throws -> T {
        try await JSONDecoder().decode(type, from: github(path))
    }

    private func workflow(_ name: String, at sha: String) async throws -> (Int64, String) {
        let path = ".github/workflows/" + name
        let workflow = try await get("/actions/workflows/" + name, as: Workflow.self)
        let file = try await get("/contents/\(path)?ref=\(sha)", as: Object.self)
        guard workflow.id > 0, workflow.path == path, workflow.state == "active",
              file.type == "file", DeploymentState.validSHA(file.sha) else { throw Problem.unavailable }
        return (workflow.id, file.sha)
    }

    /// The API accepts a tag as the workflow ref. Require a published immutable
    /// release with a lightweight tag and read both files at the peeled commit.
    func inspect() async throws -> Pin {
        let repo = try await get("", as: Repository.self)
        let environment = try await github("/environments/" + target.environment.rawValue)
        let env = try JSONDecoder().decode(Environment.self, from: environment)
        let canonicalEnvironment = try JSONSerialization.data(
            withJSONObject: JSONSerialization.jsonObject(with: environment), options: .sortedKeys)
        let release = try await get("/releases/tags/" + target.tag, as: Release.self)
        let ref = try await get("/git/ref/tags/" + target.tag, as: Ref.self)
        guard repo.full_name == target.repository, repo.id > 0, env.id > 0, env.name == target.environment.rawValue,
              release.tag_name == target.tag, release.immutable, release.id > 0, ref.object.type == "commit",
              DeploymentState.validSHA(ref.object.sha) else { throw Problem.unavailable }
        let deploy = try await workflow(target.deploy, at: ref.object.sha)
        let recover = try await workflow(target.recover, at: ref.object.sha)
        guard deploy.0 != recover.0 else { throw Problem.unavailable }
        return Pin(repository: repo.id, environment: env.id, release: release.id, deploy: deploy.0, recover: recover.0,
                   commit: ref.object.sha, deployBlob: deploy.1, recoverBlob: recover.1,
                   environmentDigest: Data(SHA256.hash(data: canonicalEnvironment)).base64EncodedString())
    }

    func verify(_ sha: String) async throws {
        guard DeploymentState.validSHA(sha),
              try await get("/git/commits/" + sha, as: Commit.self).sha == sha else { throw Problem.unavailable }
    }

    func health() async throws -> DeploymentState.Live {
        var request = try makeRequest(to: "https://\(target.healthHost)/.well-known/octopod-health", timeout: 10)
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        let live = try await JSONDecoder().decode(DeploymentState.Live.self, from: send(request))
        guard live.repository == target.repository, live.environment == target.environment.rawValue,
              DeploymentState.validSHA(live.revision) else { throw Problem.unavailable }
        return live
    }

    func dispatch(_ operation: DeploymentState.Operation, pin: Pin, expected: String) async throws -> Int64 {
        let workflow = operation.recovering ? pin.recover : pin.deploy
        let body = try JSONSerialization.data(withJSONObject: [
            "ref": "refs/tags/" + target.tag,
            "inputs": ["environment": target.environment.rawValue, "revision": operation.revision,
                       "expected_revision": expected, "operation_id": operation.id.uuidString]
        ])
        let data = try await github("/actions/workflows/\(workflow)/dispatches", body: body)
        let id = try JSONDecoder().decode(Receipt.self, from: data).workflow_run_id
        guard id > 0 else { throw Problem.uncertain }
        return id
    }

    /// A crash may lose the dispatch reply. A bounded search is useful only
    /// when it covers all candidates and there is exactly one matching name.
    func run(_ operation: DeploymentState.Operation, pin: Pin) async throws -> Run {
        let workflow = operation.recovering ? pin.recover : pin.deploy
        let title = "Octopod " + operation.id.uuidString
        let id: Int64
        if let recorded = operation.run {
            id = recorded
        } else {
            let since = operation.started.addingTimeInterval(-120).ISO8601Format()
            let filter = "event=workflow_dispatch&head_sha=\(pin.commit)&created=%3E%3D\(since)&per_page=100"
            let list = try await get("/actions/workflows/\(workflow)/runs?\(filter)", as: Runs.self)
            let matching = list.workflow_runs.filter { $0.display_title == title }
            guard list.total_count == list.workflow_runs.count, matching.count == 1, let match = matching.first,
                  match.id > 0 else { throw Problem.uncertain }
            id = match.id
        }
        let run = try await get("/actions/runs/\(id)", as: Run.self)
        guard run.id == id, run.run_attempt == 1, run.event == "workflow_dispatch", run.workflow_id == workflow,
              run.repository.id == pin.repository, run.display_title == title, run.head_sha == pin.commit
        else { throw Problem.uncertain }
        return run
    }
}
