import Security
import XCTest
@testable import HerdyApp

final class HelperMigrationTests: XCTestCase {
    private let account = "/tmp/probe/assistant.json\nprovider"
    private let fixture = Data("test-fixture".utf8)

    func testExistenceCheckDoesNotTriggerMigration() throws {
        let credentials = HelperCredentials { operation, name, _, _ in
            XCTAssertEqual(operation, "exists")
            return (name == self.account ? errSecSuccess : errSecItemNotFound, nil)
        }
        XCTAssertEqual(try credentials.call("exists", account: account).0, errSecSuccess)
    }

    func testDeniedAccessDoesNotFallBackToOldCredential() throws {
        var calls = 0
        let credentials = HelperCredentials { _, name, _, _ in
            calls += 1
            XCTAssertNotEqual(name, self.account)
            return (errSecUserCanceled, nil)
        }
        XCTAssertEqual(try credentials.call("read", account: account).0, errSecUserCanceled)
        XCTAssertEqual(calls, 1)
    }

    func testMigrationKeepsLegacyOnWriteOrVerificationFailure() throws {
        for failWrite in [true, false] {
            var written = false
            let credentials = HelperCredentials { operation, name, _, _ in
                XCTAssertNotEqual(operation, "remove")
                if name == self.account { return (errSecSuccess, self.fixture) }
                if operation == "save" {
                    written = true
                    return (failWrite ? errSecAuthFailed : errSecSuccess, nil)
                }
                return written ? (errSecSuccess, Data("wrong".utf8)) : (errSecItemNotFound, nil)
            }
            XCTAssertEqual(try credentials.call("read", account: account).0, failWrite ? errSecAuthFailed : errSecDecode)
            XCTAssertTrue(written)
        }
    }

    func testNewStoreReadsOnlyHelperOwnedItemEvenIfCleanupFailed() throws {
        var items = [account: fixture]
        var legacyReads = 0
        func launch() -> HelperCredentials {
            HelperCredentials { operation, name, data, _ in
                switch operation {
                case "read":
                    if name == self.account { legacyReads += 1 }
                    return (items[name] == nil ? errSecItemNotFound : errSecSuccess, items[name])
                case "save":
                    items[name] = data
                    return (errSecSuccess, nil)
                case "remove":
                    XCTAssertEqual(items.count, 2)
                    return (errSecUserCanceled, nil)
                default: XCTFail(); return (errSecParam, nil)
                }
            }
        }
        for _ in 0..<3 {
            XCTAssertEqual(try launch().call("read", account: account).1, fixture)
        }
        XCTAssertEqual(legacyReads, 1)
    }
}
