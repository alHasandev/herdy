import Foundation
import Security
import XCTest
@testable import HerdyCore

final class SSHTunnelTests: XCTestCase {
    func testLegacyDatabaseConnectionConfigDecodesWithoutSSHTunnel() throws {
        let legacyJSON = """
        {
          "id": "conn-1",
          "name": "Local MySQL",
          "engine": "mysql",
          "host": "127.0.0.1",
          "port": 3306,
          "username": "root",
          "password": "secret",
          "defaultDatabase": "app",
          "redisDB": 0
        }
        """
        let decoded = try JSONDecoder().decode(DatabaseConnectionConfig.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(decoded.sshTunnel)
        XCTAssertFalse(decoded.usesSSHTunnel)
        XCTAssertEqual(decoded.host, "127.0.0.1")
        XCTAssertEqual(decoded.port, 3306)
    }

    func testSSHTunnelConfigRoundTripsAndNeverSerializesSecrets() throws {
        let tunnel = SSHTunnelConfig(
            enabled: true,
            host: "bastion.example.com",
            port: 2222,
            username: "deploy",
            authMethod: .privateKey,
            privateKeyPath: "~/.ssh/id_ed25519",
            jumpHost: "jump@edge.example.com:2200"
        )
        let config = DatabaseConnectionConfig(
            id: "ssh-conn-1",
            name: "Prod DB",
            engine: .postgresql,
            host: "127.0.0.1",
            port: 5432,
            username: "app",
            password: "db-password",
            defaultDatabase: "prod",
            sshTunnel: tunnel
        )

        let data = try JSONEncoder().encode(config)
        let jsonString = String(data: data, encoding: .utf8) ?? ""
        XCTAssertFalse(jsonString.contains("passphrase"))
        XCTAssertFalse(jsonString.contains("sshPassword"))

        let decoded = try JSONDecoder().decode(DatabaseConnectionConfig.self, from: data)
        XCTAssertTrue(decoded.usesSSHTunnel)
        XCTAssertEqual(decoded.sshTunnel, tunnel)
        XCTAssertEqual(decoded.sshTunnel?.summaryLabel, "deploy@bastion.example.com:2222")
    }

    func testResolvedForTunnelClearsSocketPathAndSSHTunnel() {
        let config = DatabaseConnectionConfig(
            id: "conn-mysql",
            name: "Remote MySQL",
            engine: .mysql,
            host: "10.0.0.5",
            port: 3306,
            username: "root",
            password: "pw",
            defaultDatabase: "mydb",
            socketPath: "/tmp/mysql.sock",
            sshTunnel: SSHTunnelConfig(enabled: true, host: "bastion.example.com")
        )

        let resolved = config.resolvedForTunnel(localPort: 54321)
        XCTAssertEqual(resolved.host, "127.0.0.1")
        XCTAssertEqual(resolved.port, 54321)
        XCTAssertNil(resolved.socketPath)
        XCTAssertNil(resolved.sshTunnel)
        XCTAssertFalse(resolved.usesSSHTunnel)
    }

    func testLocalDatabaseDetectorIgnoresSSHTunneledConnections() {
        let detected = DetectedLocalDatabaseService(
            engine: .mysql,
            processName: "mysqld",
            pid: 1234,
            host: "127.0.0.1",
            port: 3306,
            source: "Homebrew"
        )

        let localDirect = DatabaseConnectionConfig(
            name: "Local",
            engine: .mysql,
            host: "127.0.0.1",
            port: 3306
        )
        XCTAssertTrue(detected.matchesSavedConnection(localDirect))

        let remoteViaSSH = DatabaseConnectionConfig(
            name: "Remote via SSH",
            engine: .mysql,
            host: "127.0.0.1",
            port: 3306,
            sshTunnel: SSHTunnelConfig(enabled: true, host: "prod.example.com")
        )
        XCTAssertFalse(detected.matchesSavedConnection(remoteViaSSH))
    }

    func testBuildSSHArgumentsForAllAuthModesAndOptions() throws {
        // 1. Agent / ~/.ssh/config default
        let agentConfig = DatabaseConnectionConfig(
            name: "Agent DB",
            engine: .mysql,
            host: "127.0.0.1",
            port: 3306,
            sshTunnel: SSHTunnelConfig(
                enabled: true,
                host: "prod-db",
                port: nil,
                username: "",
                authMethod: .agent,
                jumpHost: ""
            )
        )
        let agentArgs = try SSHTunnelManager.buildSSHArguments(
            config: agentConfig,
            localPort: 51234,
            controlSocketPath: "/tmp/herdy-ssh-test/a.sock",
            hasSecretForAskPass: false
        )
        XCTAssertTrue(agentArgs.contains("-N"))
        XCTAssertTrue(agentArgs.contains("-T"))
        XCTAssertTrue(agentArgs.contains("127.0.0.1:51234:127.0.0.1:3306"))
        XCTAssertTrue(agentArgs.contains("ExitOnForwardFailure=yes"))
        XCTAssertTrue(agentArgs.contains("StrictHostKeyChecking=accept-new"))
        XCTAssertTrue(agentArgs.contains("BatchMode=yes"))
        XCTAssertFalse(agentArgs.contains("-p"))
        XCTAssertFalse(agentArgs.contains("-l"))
        XCTAssertFalse(agentArgs.contains("-J"))
        XCTAssertEqual(agentArgs.last, "prod-db")

        // 2. Private key without passphrase vs with passphrase
        let keyConfig = DatabaseConnectionConfig(
            name: "Key DB",
            engine: .postgresql,
            host: "::1",
            port: 5432,
            sshTunnel: SSHTunnelConfig(
                enabled: true,
                host: "db.example.com",
                port: 2222,
                username: "ubuntu",
                authMethod: .privateKey,
                privateKeyPath: "/tmp/test_id_ed25519",
                jumpHost: "bastion.example.com"
            )
        )
        let keyNoPassArgs = try SSHTunnelManager.buildSSHArguments(
            config: keyConfig,
            localPort: 51235,
            controlSocketPath: "/tmp/herdy-ssh-test/b.sock",
            hasSecretForAskPass: false,
            fileExists: { $0 == "/tmp/test_id_ed25519" }
        )
        XCTAssertTrue(keyNoPassArgs.contains("127.0.0.1:51235:[::1]:5432"))
        XCTAssertTrue(keyNoPassArgs.contains("-i"))
        XCTAssertTrue(keyNoPassArgs.contains("/tmp/test_id_ed25519"))
        XCTAssertTrue(keyNoPassArgs.contains("IdentitiesOnly=yes"))
        XCTAssertTrue(keyNoPassArgs.contains("BatchMode=yes"))
        XCTAssertTrue(keyNoPassArgs.contains("-p"))
        XCTAssertTrue(keyNoPassArgs.contains("2222"))
        XCTAssertTrue(keyNoPassArgs.contains("-l"))
        XCTAssertTrue(keyNoPassArgs.contains("ubuntu"))
        XCTAssertTrue(keyNoPassArgs.contains("-J"))
        XCTAssertTrue(keyNoPassArgs.contains("bastion.example.com"))

        let keyWithPassArgs = try SSHTunnelManager.buildSSHArguments(
            config: keyConfig,
            localPort: 51236,
            controlSocketPath: "/tmp/herdy-ssh-test/c.sock",
            hasSecretForAskPass: true,
            fileExists: { $0 == "/tmp/test_id_ed25519" }
        )
        XCTAssertFalse(keyWithPassArgs.contains("BatchMode=yes"))
        XCTAssertTrue(keyWithPassArgs.contains("NumberOfPasswordPrompts=1"))

        // 3. Password auth
        let passConfig = DatabaseConnectionConfig(
            name: "Pass DB",
            engine: .redis,
            host: "redis.internal",
            port: 6379,
            sshTunnel: SSHTunnelConfig(
                enabled: true,
                host: "ssh.example.com",
                username: "ops",
                authMethod: .password
            )
        )
        XCTAssertThrowsError(try SSHTunnelManager.buildSSHArguments(
            config: passConfig,
            localPort: 51237,
            controlSocketPath: "/tmp/herdy-ssh-test/d.sock",
            hasSecretForAskPass: false
        ))
        let passArgs = try SSHTunnelManager.buildSSHArguments(
            config: passConfig,
            localPort: 51237,
            controlSocketPath: "/tmp/herdy-ssh-test/d.sock",
            hasSecretForAskPass: true
        )
        XCTAssertTrue(passArgs.contains("PubkeyAuthentication=no"))
        XCTAssertTrue(passArgs.contains("PreferredAuthentications=keyboard-interactive,password"))
        XCTAssertTrue(passArgs.contains("NumberOfPasswordPrompts=1"))
    }

    func testBuildSSHArgumentsRejectsOptionInjectionAndMissingKey() {
        let injectedHost = DatabaseConnectionConfig(
            name: "Bad Host",
            engine: .mysql,
            sshTunnel: SSHTunnelConfig(enabled: true, host: "-oProxyCommand=id")
        )
        XCTAssertThrowsError(try SSHTunnelManager.buildSSHArguments(
            config: injectedHost,
            localPort: 51238,
            controlSocketPath: "/tmp/herdy-ssh-test/e.sock",
            hasSecretForAskPass: false
        ))

        let injectedJump = DatabaseConnectionConfig(
            name: "Bad Jump",
            engine: .mysql,
            sshTunnel: SSHTunnelConfig(enabled: true, host: "good.host", jumpHost: "-oPermitLocalCommand=yes")
        )
        XCTAssertThrowsError(try SSHTunnelManager.buildSSHArguments(
            config: injectedJump,
            localPort: 51239,
            controlSocketPath: "/tmp/herdy-ssh-test/f.sock",
            hasSecretForAskPass: false
        ))

        let missingKey = DatabaseConnectionConfig(
            name: "Missing Key",
            engine: .mysql,
            sshTunnel: SSHTunnelConfig(
                enabled: true,
                host: "good.host",
                authMethod: .privateKey,
                privateKeyPath: "/nonexistent/id_ed25519"
            )
        )
        XCTAssertThrowsError(try SSHTunnelManager.buildSSHArguments(
            config: missingKey,
            localPort: 51240,
            controlSocketPath: "/tmp/herdy-ssh-test/g.sock",
            hasSecretForAskPass: false,
            fileExists: { _ in false }
        ))
    }

    func testFormatSSHErrorProducesFriendlyDiagnostics() {
        let hostChanged = SSHTunnelManager.formatSSHError(
            "@@@@ WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED! @@@@",
            sshHost: "db.example.com"
        )
        XCTAssertTrue(hostChanged.contains("ssh-keygen -R db.example.com"))

        let permDenied = SSHTunnelManager.formatSSHError(
            "Permission denied (publickey,keyboard-interactive).",
            sshHost: "db.example.com"
        )
        XCTAssertTrue(permDenied.contains("authentication failed"))

        let badResolve = SSHTunnelManager.formatSSHError(
            "ssh: Could not resolve hostname bad.local: nodename nor servname provided",
            sshHost: "bad.local"
        )
        XCTAssertTrue(badResolve.contains("Could not resolve SSH hostname"))

        let refused = SSHTunnelManager.formatSSHError(
            "ssh: connect to host db.example.com port 2222: Connection refused",
            sshHost: "db.example.com"
        )
        XCTAssertTrue(refused.contains("Connection refused"))

        let badKeyPerms = SSHTunnelManager.formatSSHError(
            "Permissions 0644 for '/Users/test/.ssh/id_rsa' are too open.\nWARNING: UNPROTECTED PRIVATE KEY FILE!",
            sshHost: "db.example.com"
        )
        XCTAssertTrue(badKeyPerms.contains("chmod 600"))
    }

    func testAllocateLocalPortReturnsValidEphemeralPort() throws {
        let port = try SSHTunnelManager.allocateLocalPort()
        XCTAssertTrue((1024...65535).contains(port))
    }

    func testSSHCredentialStoreLifecycleAndCaching() throws {
        var storage: [String: Data] = [:]
        var readCalls = 0

        let store = SSHCredentialStore(
            service: "dev.herdy.app.ssh.test",
            useDataProtection: false,
            updateKeychain: { query, attributes in
                let account = (query as NSDictionary)[kSecAttrAccount] as? String ?? ""
                guard storage[account] != nil else { return errSecItemNotFound }
                if let data = (attributes as NSDictionary)[kSecValueData] as? Data {
                    storage[account] = data
                }
                return errSecSuccess
            },
            addKeychain: { item, _ in
                let account = (item as NSDictionary)[kSecAttrAccount] as? String ?? ""
                let data = (item as NSDictionary)[kSecValueData] as? Data ?? Data()
                storage[account] = data
                return errSecSuccess
            },
            deleteKeychain: { query in
                let account = (query as NSDictionary)[kSecAttrAccount] as? String ?? ""
                guard storage.removeValue(forKey: account) != nil else { return errSecItemNotFound }
                return errSecSuccess
            },
            readKeychain: { query, result in
                readCalls += 1
                let dict = query as NSDictionary
                let account = dict[kSecAttrAccount] as? String ?? ""
                guard let data = storage[account] else { return errSecItemNotFound }
                if dict[kSecReturnData] as? Bool == true {
                    result?.pointee = data as CFData
                }
                return errSecSuccess
            }
        )

        XCTAssertFalse(try store.hasSecret(for: "conn-1", kind: .password))
        try store.setSecret("s3cr3t", for: "conn-1", kind: .password, label: "user@host")
        try store.setSecret("keypass", for: "conn-1", kind: .passphrase, label: "user@host")

        XCTAssertTrue(try store.hasSecret(for: "conn-1", kind: .password))
        XCTAssertTrue(try store.hasSecret(for: "conn-1", kind: .passphrase))
        XCTAssertEqual(try store.secret(for: "conn-1", kind: .password), "s3cr3t")
        XCTAssertEqual(try store.secret(for: "conn-1", kind: .passphrase), "keypass")
        let readsAfterCaching = readCalls

        // Repeated reads use in-memory cache without querying Keychain again.
        XCTAssertEqual(try store.secret(for: "conn-1", kind: .password), "s3cr3t")
        XCTAssertEqual(readCalls, readsAfterCaching)

        try store.setSecret("updated-pw", for: "conn-1", kind: .password, label: "user@host")
        XCTAssertEqual(try store.secret(for: "conn-1", kind: .password), "updated-pw")

        // A fresh store instance reads the persisted secret once from Keychain.
        let freshStore = SSHCredentialStore(
            service: "dev.herdy.app.ssh.test",
            useDataProtection: false,
            updateKeychain: { _, _ in errSecItemNotFound },
            addKeychain: { _, _ in errSecSuccess },
            deleteKeychain: { _ in errSecSuccess },
            readKeychain: { query, result in
                readCalls += 1
                let dict = query as NSDictionary
                let account = dict[kSecAttrAccount] as? String ?? ""
                guard let data = storage[account] else { return errSecItemNotFound }
                if dict[kSecReturnData] as? Bool == true {
                    result?.pointee = data as CFData
                }
                return errSecSuccess
            }
        )
        XCTAssertEqual(try freshStore.secret(for: "conn-1", kind: .password), "updated-pw")

        try store.deleteAllSecrets(for: "conn-1")
        XCTAssertFalse(try store.hasSecret(for: "conn-1", kind: .password))
        XCTAssertFalse(try store.hasSecret(for: "conn-1", kind: .passphrase))
        XCTAssertTrue(storage.isEmpty)
    }

    func testServiceCatalogEnvSnippetReflectsSSHTunnelState() {
        let conn = DatabaseConnectionConfig(
            name: "Prod MySQL",
            engine: .mysql,
            host: "10.10.0.15",
            port: 3306,
            username: "app",
            password: "pw",
            defaultDatabase: "prod_db",
            sshTunnel: SSHTunnelConfig(enabled: true, host: "bastion.example.com", username: "deploy")
        )

        let inactiveSnippet = ServiceCatalog.envSnippet(for: conn, activeTunnelPort: nil)
        XCTAssertTrue(inactiveSnippet.contains("SSH tunnel required via deploy@bastion.example.com"))
        XCTAssertTrue(inactiveSnippet.contains("DB_HOST=10.10.0.15"))
        XCTAssertTrue(inactiveSnippet.contains("DB_PORT=3306"))

        let activeSnippet = ServiceCatalog.envSnippet(for: conn, activeTunnelPort: 54999)
        XCTAssertTrue(activeSnippet.contains("# via SSH tunnel (deploy@bastion.example.com -> 10.10.0.15:3306)"))
        XCTAssertTrue(activeSnippet.contains("DB_HOST=127.0.0.1"))
        XCTAssertTrue(activeSnippet.contains("DB_PORT=54999"))
    }
}
