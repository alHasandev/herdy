import Foundation
import XCTest
@testable import HerdyCore

final class DockerColimaTests: XCTestCase {
    func testMissingContextIsCreatedAndActivated() throws {
        let manager = ColimaManager()
        for (profile, context) in [("default", "colima"), ("dev", "colima-dev")] {
            var calls = [[String]]()
            try manager.activateDockerContext(profile: profile) { args in
                calls.append(args)
                return calls.count == 1 ? (1, "context not found: open meta.json: no such file or directory") : (0, "")
            }
            let use = ["context", "use", context]
            XCTAssertEqual(calls, [use, ["context", "create", context, "--docker",
                                         "host=unix://\(manager.socketPath(for: profile))"], use])
        }
    }

    func testContextActivationLeavesExistingContextsAlone() throws {
        let manager = ColimaManager()
        var calls = [[String]]()
        try manager.activateDockerContext(profile: "default") { calls.append($0); return (0, "") }
        XCTAssertThrowsError(try manager.activateDockerContext(profile: "default") {
            calls.append($0)
            return (1, "permission denied")
        })
        XCTAssertEqual(calls, Array(repeating: ["context", "use", "colima"], count: 2))
    }

    func testContextRecoveryStopsOnFailure() {
        for failure in [2, 3] {
            var count = 0
            XCTAssertThrowsError(try ColimaManager().activateDockerContext(profile: "default") { _ in
                count += 1
                return count == 1 || count == failure ? (1, "context not found") : (0, "")
            })
            XCTAssertEqual(count, failure)
        }
    }

    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("herdy-docker-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    // MARK: - Config Persistence

    func testHerdyConfigDecodesWithoutDockerKeyAndRoundTripsDockerSettings() throws {
        let legacyJSON = """
        {
          "tld": "test",
          "parkedPaths": ["/tmp/sites"],
          "httpPort": 80,
          "httpsPort": 443
        }
        """
        let decoder = JSONDecoder()
        let decodedLegacy = try decoder.decode(HerdyConfig.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decodedLegacy.docker, DockerSettings())
        XCTAssertEqual(decodedLegacy.docker.activeProfile, "default")
        XCTAssertFalse(decodedLegacy.docker.autoStartOnCoreServices)
        XCTAssertFalse(decodedLegacy.docker.stopOnQuit)
        XCTAssertTrue(decodedLegacy.docker.customComposeDirs.isEmpty)

        var updated = decodedLegacy
        updated.docker = DockerSettings(
            activeProfile: "work",
            autoStartOnCoreServices: true,
            stopOnQuit: true,
            customComposeDirs: ["/tmp/stack"]
        )
        let encoded = try JSONEncoder().encode(updated)
        let roundTripped = try decoder.decode(HerdyConfig.self, from: encoded)
        XCTAssertEqual(roundTripped.docker, updated.docker)
    }

    // MARK: - ColimaConfigParser

    func testParseColimaListNDJSONAndJSONArray() {
        let ndjson = """
        {"name":"work","status":"Stopped","arch":"x86_64","cpus":4,"memory":8589934592,"disk":64424509440,"runtime":"docker"}
        {"name":"k8s","status":"Running","arch":"aarch64","cpus":2,"memory":4294967296,"disk":32212254720,"runtime":"containerd","address":"192.168.5.10"}
        {"name":"default","status":"Running","arch":"aarch64","cpus":4,"memory":8589934592,"disk":107374182400,"runtime":"docker","address":"192.168.5.2"}
        """

        let parsedNDJSON = ColimaConfigParser.parseColimaListJSON(Data(ndjson.utf8))
        XCTAssertEqual(parsedNDJSON.map(\.name), ["default", "k8s", "work"])
        XCTAssertTrue(parsedNDJSON[0].status.isRunning)
        XCTAssertTrue(parsedNDJSON[0].isDockerRuntime)
        XCTAssertEqual(parsedNDJSON[0].memoryGiB, 8.0, accuracy: 0.01)
        XCTAssertEqual(parsedNDJSON[0].diskGiB, 100)
        XCTAssertEqual(parsedNDJSON[0].address, "192.168.5.2")

        XCTAssertFalse(parsedNDJSON[1].isDockerRuntime)
        XCTAssertEqual(parsedNDJSON[2].status, .stopped)

        let jsonArray = """
        [{"name":"default","status":"Stopped","arch":"aarch64","cpus":2,"memory":4294967296,"disk":64424509440,"runtime":"docker"}]
        """
        let parsedArray = ColimaConfigParser.parseColimaListJSON(Data(jsonArray.utf8))
        XCTAssertEqual(parsedArray.count, 1)
        XCTAssertEqual(parsedArray.first?.name, "default")
        XCTAssertTrue(ColimaConfigParser.parseColimaListJSON(Data()).isEmpty)
    }

    func testParseColimaYAMLAndBuildStartArguments() {
        let yaml = """
        # Colima configuration
        cpu: 4
        memory: 8
        disk: 120
        arch: aarch64
        vmType: vz
        mountType: virtiofs
        rosetta: true
        mountInotify: true
        network:
          address: true
          dns:
            - 1.1.1.1
            - 8.8.8.8 # google dns
        """

        let parsed = ColimaConfigParser.parseColimaYAML(yaml, profileName: "dev")
        XCTAssertEqual(parsed.profileName, "dev")
        XCTAssertEqual(parsed.cpu, 4)
        XCTAssertEqual(parsed.memoryGiB, 8)
        XCTAssertEqual(parsed.diskGiB, 120)
        XCTAssertEqual(parsed.arch, .aarch64)
        XCTAssertEqual(parsed.vmType, .vz)
        XCTAssertEqual(parsed.mountType, .virtiofs)
        XCTAssertTrue(parsed.rosetta)
        XCTAssertTrue(parsed.mountInotify)
        XCTAssertTrue(parsed.networkAddress)
        XCTAssertEqual(parsed.dnsServers, ["1.1.1.1", "8.8.8.8"])

        let vzArgs = ColimaConfigParser.buildStartArguments(for: parsed)
        XCTAssertTrue(vzArgs.contains("--vz-rosetta"))
        XCTAssertTrue(vzArgs.contains("--mount-inotify"))
        XCTAssertTrue(vzArgs.contains("--network-address"))
        XCTAssertTrue(vzArgs.contains("1.1.1.1"))
        XCTAssertTrue(vzArgs.contains("8.8.8.8"))
        XCTAssertTrue(vzArgs.contains("--activate=false"))

        var qemuCfg = parsed
        qemuCfg.vmType = .qemu
        let qemuArgs = ColimaConfigParser.buildStartArguments(for: qemuCfg)
        XCTAssertFalse(qemuArgs.contains("--vz-rosetta"))
    }

    func testValidateProfileNameAndMergeCLIPluginsExtraDir() throws {
        XCTAssertEqual(ColimaConfigParser.validateProfileName(" Default "), "default")
        XCTAssertEqual(ColimaConfigParser.validateProfileName("work-arm_1"), "work-arm_1")
        XCTAssertNil(ColimaConfigParser.validateProfileName("../escape"))
        XCTAssertNil(ColimaConfigParser.validateProfileName("has space"))
        XCTAssertNil(ColimaConfigParser.validateProfileName(""))

        let pluginDir = "/opt/homebrew/lib/docker/cli-plugins"

        // New config creation
        let (createdData, createdChanged) = try ColimaConfigParser.mergeCLIPluginsExtraDir(
            in: nil,
            pluginDir: pluginDir
        )
        XCTAssertTrue(createdChanged)
        XCTAssertTrue(ColimaConfigParser.hasCLIPluginDir(in: createdData, pluginDir: pluginDir))

        // Idempotent second run
        let (_, secondChanged) = try ColimaConfigParser.mergeCLIPluginsExtraDir(
            in: createdData,
            pluginDir: pluginDir
        )
        XCTAssertFalse(secondChanged)

        // Preserves existing keys
        let existing = """
        {
          "auths": { "ghcr.io": { "auth": "abc" } },
          "credsStore": "osxkeychain",
          "cliPluginsExtraDirs": ["/custom/dir"]
        }
        """
        let (mergedData, mergedChanged) = try ColimaConfigParser.mergeCLIPluginsExtraDir(
            in: Data(existing.utf8),
            pluginDir: pluginDir
        )
        XCTAssertTrue(mergedChanged)
        let dict = try XCTUnwrap(JSONSerialization.jsonObject(with: mergedData) as? [String: Any])
        XCTAssertEqual(dict["credsStore"] as? String, "osxkeychain")
        XCTAssertNotNil(dict["auths"])
        XCTAssertEqual(dict["cliPluginsExtraDirs"] as? [String], ["/custom/dir", pluginDir])
    }

    // MARK: - DockerOutputParser

    func testParseContainersNDJSONPortsAndLabels() {
        let ndjson = """
        {"ID":"abc123def4567890","Names":"/my-web","Image":"nginx:alpine","Command":"\\"nginx -g 'daemon off;'\\"","CreatedAt":"2026-12-15","RunningFor":"2 hours","Status":"Up 2 hours","State":"running","Ports":"0.0.0.0:8080->80/tcp, [::]:8080->80/tcp, 443/tcp","Labels":"com.docker.compose.project=myapp,com.docker.compose.service=web,com.docker.compose.project.working_dir=/tmp/myapp"}
        {"ID":"111222333444","Names":"redis-cache","Image":"redis:7","Command":"\\"redis-server\\"","CreatedAt":"2026-12-14","RunningFor":"1 day","Status":"Exited (0) 3 hours ago","State":"exited","Ports":"","Labels":""}
        """

        let containers = DockerOutputParser.parseContainersNDJSON(ndjson)
        XCTAssertEqual(containers.count, 2)

        let web = containers[0]
        XCTAssertEqual(web.name, "my-web")
        XCTAssertEqual(web.shortID, "abc123def456")
        XCTAssertTrue(web.state.isRunning)
        XCTAssertEqual(web.composeProject, "myapp")
        XCTAssertEqual(web.composeService, "web")
        XCTAssertEqual(web.ports.count, 2) // 8080->80/tcp deduplicated + 443/tcp exposed
        XCTAssertEqual(web.ports[0].browserURL?.absoluteString, "http://127.0.0.1:8080")
        XCTAssertNil(web.ports[1].browserURL)

        let redis = containers[1]
        XCTAssertEqual(redis.state, .exited)
        XCTAssertTrue(redis.ports.isEmpty)
    }

    func testParseStatsAndInspectJSON() throws {
        let statsLine = """
        {"ID":"abc123def456","Name":"my-web","CPUPerc":"1.25%","MemUsage":"24MiB / 4GiB","MemPerc":"0.59%","NetIO":"1.2kB / 900B","BlockIO":"0B / 0B","PIDs":"4"}
        """
        let stats = DockerOutputParser.parseStatsNDJSON(statsLine)
        XCTAssertEqual(stats.count, 1)
        XCTAssertEqual(stats[0].cpuPercent, "1.25%")
        XCTAssertEqual(stats[0].memUsage, "24MiB / 4GiB")

        let inspectJSON = """
        [
          {
            "Id": "abc123def4567890",
            "Name": "/my-web",
            "Created": "2026-12-15T00:00:00Z",
            "Config": {
              "Image": "nginx:alpine",
              "WorkingDir": "/app",
              "Entrypoint": ["/docker-entrypoint.sh"],
              "Cmd": ["nginx", "-g", "daemon off;"],
              "Env": ["APP_ENV=local", "PORT=8080"],
              "Labels": {"com.docker.compose.project": "myapp"}
            },
            "State": {"Status": "running"},
            "HostConfig": {"RestartPolicy": {"Name": "unless-stopped"}},
            "Mounts": [{"Type": "bind", "Source": "/tmp/app", "Destination": "/app", "RW": true}],
            "NetworkSettings": {
              "Ports": {"80/tcp": [{"HostIp": "0.0.0.0", "HostPort": "8080"}]},
              "Networks": {"bridge": {"IPAddress": "172.17.0.2", "Gateway": "172.17.0.1", "MacAddress": "02:42:ac:11:00:02"}}
            }
          }
        ]
        """
        let inspected = try DockerOutputParser.parseInspectJSON(Data(inspectJSON.utf8))
        XCTAssertEqual(inspected.name, "my-web")
        XCTAssertEqual(inspected.restartPolicy, "unless-stopped")
        XCTAssertEqual(inspected.env.count, 2)
        XCTAssertEqual(inspected.mounts.first?.destination, "/app")
        XCTAssertEqual(inspected.networks.first?.ipAddress, "172.17.0.2")
        XCTAssertEqual(inspected.ports.first?.hostPort, 8080)
    }

    func testActiveComposeServicesCountMissingStoppedAndScaledServices() {
        let rows = [
            ("web", "running", "False"), ("web", "running", "False"),
            ("api", "exited", "False"), ("api", "running", "True"),
            ("rustfs", "exited", "False")
        ].enumerated().map { index, row in
            #"{"ID":"c\#(index)","State":"\#(row.1)","Labels":"com.docker.compose.service=\#(row.0),com.docker.compose.oneoff=\#(row.2)"}"#
        }
        let containers = DockerOutputParser.parseContainersNDJSON(rows.joined(separator: "\n"))
        var stack = DockerComposeStack(id: "portal", name: "portal", status: "running(3)",
                                       configFiles: [], workingDir: "", source: .dockerDaemon, containers: containers)
        XCTAssertEqual(stack.totalCount, 5)
        stack.activeServices = ["web", "api", "worker"]
        XCTAssertEqual(stack.displayStatus, "1/3 services running")
        XCTAssertEqual(stack.serviceContainers.count, 3)
        stack.activeServices = ["web", "api", "worker", "rustfs"]
        XCTAssertEqual(stack.displayStatus, "1/4 services running")
        stack.activeServices = ["api"]
        XCTAssertFalse(stack.isRunning)
    }

    func testComposeProfileSelection() {
        let env = ["COMPOSE_PROFILES": "local-s3,dev"]
        XCTAssertEqual(DockerManager.composeProfileArguments(command: "docker compose up", environment: env),
                       ["--profile", "local-s3", "--profile", "dev"])
        XCTAssertEqual(DockerManager.composeProfileArguments(command: "docker compose --profile=dev --profile 'test' up", environment: env),
                       ["--profile", "dev", "--profile", "test"])
        XCTAssertEqual(DockerManager.composeProfileArguments(command: "COMPOSE_PROFILES=dev docker compose up", environment: [:]),
                       ["--profile", "dev"])
    }

    func testMergeComposeStacksWithSitesAndCustomFolders() throws {
        let siteDir = tempRoot.appendingPathComponent("laravel-app", isDirectory: true)
        let customDir = tempRoot.appendingPathComponent("custom-stack", isDirectory: true)
        try FileManager.default.createDirectory(at: siteDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: customDir, withIntermediateDirectories: true)
        try "services:\n  app:\n    image: nginx:alpine\n".write(
            to: siteDir.appendingPathComponent("compose.yaml"),
            atomically: true,
            encoding: .utf8
        )
        try "services:\n  redis:\n    image: redis:7\n".write(
            to: customDir.appendingPathComponent("docker-compose.yml"),
            atomically: true,
            encoding: .utf8
        )

        let site = DetectedSite(
            id: "laravel-app",
            name: "laravel-app",
            domain: "laravel-app.test",
            path: siteDir.path,
            runtime: .laravel,
            documentRoot: "public"
        )

        let daemonJSON = """
        [{"Name":"laravel-app","Status":"running(1)","ConfigFiles":"\(siteDir.appendingPathComponent("compose.yaml").path)"}]
        """
        let daemonStacks = DockerOutputParser.parseComposeListJSON(Data(daemonJSON.utf8))

        let container = DockerContainer(
            id: "c1",
            shortID: "c1",
            name: "laravel-app-app-1",
            image: "nginx:alpine",
            command: "nginx",
            createdAt: "",
            runningFor: "",
            status: "Up 5m",
            state: .running,
            ports: [],
            composeProject: "laravel-app",
            composeService: "app",
            labels: ["com.docker.compose.project.working_dir": siteDir.path]
        )

        let merged = DockerOutputParser.mergeComposeStacks(
            daemonStacks: daemonStacks,
            containers: [container],
            sites: [site],
            customDirs: [customDir.path]
        )

        XCTAssertEqual(merged.count, 2)
        let siteStack = try XCTUnwrap(merged.first { $0.name == "laravel-app" })
        XCTAssertEqual(siteStack.source, .herdySite(siteID: "laravel-app", siteName: "laravel-app"))
        XCTAssertEqual(siteStack.containers.count, 1)
        XCTAssertTrue(siteStack.isRunning)

        let customStack = try XCTUnwrap(merged.first { $0.name == "custom-stack" })
        XCTAssertEqual(customStack.source, .customFolder)
        XCTAssertFalse(customStack.isRunning)
    }

    func testParseImagesVolumesNetworksAndCommandBuilders() throws {
        let imagesOut = """
        {"ID":"sha256:111","Repository":"nginx","Tag":"alpine","Size":"42MB","CreatedSince":"2 weeks ago","CreatedAt":"2026-12-01"}
        {"ID":"sha256:222","Repository":"<none>","Tag":"<none>","Size":"100MB","CreatedSince":"3 days ago","CreatedAt":"2026-12-10"}
        """
        let images = DockerOutputParser.parseImagesNDJSON(imagesOut)
        XCTAssertEqual(images.count, 2)
        XCTAssertEqual(images[0].fullReference, "nginx:alpine")
        XCTAssertTrue(images[1].isDangling)

        let volumesOut = """
        {"Name":"pgdata","Driver":"local","Mountpoint":"/var/lib/docker/volumes/pgdata/_data","Scope":"local","CreatedAt":"2026-12-10"}
        """
        let volumes = DockerOutputParser.parseVolumesNDJSON(volumesOut)
        XCTAssertEqual(volumes.first?.name, "pgdata")

        let networksOut = """
        {"ID":"net1","Name":"bridge","Driver":"bridge","Scope":"local"}
        {"ID":"net2","Name":"my_net","Driver":"bridge","Scope":"local"}
        """
        let networks = DockerOutputParser.parseNetworksNDJSON(networksOut)
        XCTAssertEqual(networks.map(\.name), ["my_net", "bridge"])
        XCTAssertFalse(networks[0].isBuiltIn)
        XCTAssertTrue(networks[1].isBuiltIn)

        let runArgs = try DockerOutputParser.buildRunArguments(for: DockerRunContainerRequest(
            image: "nginx:alpine",
            name: "demo-web",
            ports: [DockerPortMappingInput(hostPort: "8088", containerPort: "80")],
            env: [DockerEnvVar(key: "ENV", value: "local")],
            volumes: [DockerVolumeMountInput(hostPath: "/tmp/html", containerPath: "/usr/share/nginx/html", readOnly: true)],
            restartPolicy: "unless-stopped",
            detach: true
        ))
        XCTAssertEqual(runArgs, [
            "run", "-d", "--name", "demo-web", "--restart", "unless-stopped",
            "-p", "8088:80", "-e", "ENV=local", "-v", "/tmp/html:/usr/share/nginx/html:ro", "nginx:alpine"
        ])

        let shellCmd = DockerOutputParser.buildShellTerminalCommand(
            dockerBinary: "/opt/homebrew/bin/docker",
            socketPath: "/Users/me/.colima/default/docker.sock",
            containerID: "abc123"
        )
        XCTAssertTrue(shellCmd.contains("DOCKER_HOST='unix:///Users/me/.colima/default/docker.sock'"))
        XCTAssertTrue(shellCmd.contains("exec -it 'abc123'"))
    }
}
