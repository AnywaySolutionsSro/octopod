import Foundation
import Testing
@testable import MCAccess

struct ReleaseEnrollmentTests {
    @Test func rejectChangesBetweenStatAndRead() {
        let bytes = Data("ab\n".utf8)
        for count in [-1, 1, 3] {
            #expect(AuthorizedKeysInstaller.enrollmentText(bytes, read: count, expected: 2) == nil)
        }
        #expect(AuthorizedKeysInstaller.enrollmentText(bytes, read: 2, expected: 2) == "ab")
    }
}
