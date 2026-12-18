import CryptoKit
import Foundation
import MCProtocol

extension HostEngine {
    func changeMCPAccess(
        _ change: MCPAccessChange, state: inout ManagerState, sessions: [SessionInfo], projects: [ProjectInfo]
    ) throws {
        var clients = state.mcpClients ?? []
        switch change {
        case .revoke(let id):
            guard let index = clients.firstIndex(where: { $0.id == id }) else { throw ManagerIssue.stale }
            clients.remove(at: index)
        case .enroll(var grant):
            let now = Int(clock().timeIntervalSince1970)
            clients.removeAll { $0.expires <= now }
            guard state.mode == .active, clients.count < 16,
                  grant.expires > now, grant.expires <= now + 86_400,
                  (try? Curve25519.Signing.PublicKey(rawRepresentation: grant.publicKey)) != nil,
                  grant.claims == nil, grant.projectIdentity == nil,
                  !clients.contains(where: { $0.publicKey == grant.publicKey || $0.id == grant.id }),
                  Set(grant.controls).count == grant.controls.count,
                  projects.contains(where: { $0.path == grant.project && $0.isGitRepository }) ||
                      admittedProject(grant.project, state: state) != nil,
                  inventoryAllows(grant.project, state: state, provider: true)
            else { throw ManagerIssue.invalid }
            if grant.role == .manager, grant.controls.isEmpty {
                guard grant.assignment == nil, grant.session == nil else { throw ManagerIssue.invalid }
            } else {
                guard let job = state.jobs.first(where: { $0.id == grant.assignment && $0.project == grant.project })
                else { throw ManagerIssue.invalid }
                if grant.controls == [.start] {
                    guard grant.role == .manager, job.phase == .queued, job.worker == nil, grant.session == nil
                    else { throw ManagerIssue.ineligible }
                } else {
                    guard !grant.controls.contains(.start), grant.role == .manager || grant.controls.isEmpty,
                          let worker = sessions.first(where: { $0.id == grant.session }),
                          state.permitsMCPWorker(worker, for: job)
                    else { throw ManagerIssue.ineligible }
                }
            }
            grant.projectIdentity = try Self.mcpProjectIdentity(grant.project)
            clients.append(grant)
        }
        state.mcpClients = clients
    }

    static func mcpProjectIdentity(_ project: String) throws -> String {
        // Foundation shortens /private/var to /var. Use the same physical
        // spelling as the project scanner and reject linked parents.
        guard let resolved = realpath(project, nil) else { throw ManagerIssue.invalid }
        defer { free(resolved) }
        guard String(validatingCString: resolved) == project else { throw ManagerIssue.invalid }
        return try [project, project + "/.git"].map { path in
            var info = stat()
            guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                  info.st_uid == getuid(), info.st_mode & 0o022 == 0 else { throw ManagerIssue.invalid }
            return "\(info.st_dev)-\(info.st_ino)-\(info.st_birthtimespec.tv_sec)-\(info.st_birthtimespec.tv_nsec)"
        }.joined(separator: "/")
    }
}

extension ManagerState {
    /// Enrollment and each use require the assignment's current implementation worker.
    func permitsMCPWorker(_ session: SessionInfo, for job: ManagerAssignment) -> Bool {
        job.phase == .running && job.reviewer == nil && job.worker == session.id &&
            job.project == session.projectPath && job.agent == session.agent &&
            session.permissionMode == .rules && control(of: session) == .managed
    }
}
