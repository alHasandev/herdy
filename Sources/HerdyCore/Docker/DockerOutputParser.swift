import Foundation

public enum DockerOutputParser {
    private static let composeFileCandidates = [
        "compose.yaml",
        "compose.yml",
        "docker-compose.yml",
        "docker-compose.yaml"
    ]

    // MARK: - Containers (`docker ps -a --format '{{json .}}'`)

    private struct RawDockerPS: Decodable {
        let ID: String?
        let Names: String?
        let Image: String?
        let Command: String?
        let CreatedAt: String?
        let RunningFor: String?
        let Status: String?
        let State: String?
        let Ports: String?
        let Labels: String?
    }

    public static func parseContainersNDJSON(_ output: String) -> [DockerContainer] {
        let decoder = JSONDecoder()
        var containers: [DockerContainer] = []

        for line in output.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8) else {
                continue
            }
            guard let raw = try? decoder.decode(RawDockerPS.self, from: data),
                  let id = raw.ID, !id.isEmpty else {
                continue
            }

            let name = (raw.Names ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let labels = parseLabelsCSV(raw.Labels ?? "")
            let ports = parsePortsString(raw.Ports ?? "")

            let composeProject = labels["com.docker.compose.project"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let composeService = labels["com.docker.compose.service"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let composeConfigFiles = labels["com.docker.compose.project.config_files"]?.trimmingCharacters(in: .whitespacesAndNewlines)

            containers.append(DockerContainer(
                id: id,
                shortID: String(id.prefix(12)),
                name: name.isEmpty ? String(id.prefix(12)) : name,
                image: raw.Image ?? "",
                command: (raw.Command ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "\"")),
                createdAt: raw.CreatedAt ?? "",
                runningFor: raw.RunningFor ?? "",
                status: raw.Status ?? "",
                state: DockerContainerState(rawState: raw.State ?? ""),
                ports: ports,
                composeProject: composeProject?.isEmpty == false ? composeProject : nil,
                composeService: composeService?.isEmpty == false ? composeService : nil,
                composeConfigFiles: composeConfigFiles?.isEmpty == false ? composeConfigFiles : nil,
                labels: labels
            ))
        }

        return containers.sorted { lhs, rhs in
            if lhs.state.isRunning != rhs.state.isRunning {
                return lhs.state.isRunning
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    public static func parseLabelsCSV(_ csv: String) -> [String: String] {
        guard !csv.isEmpty else { return [:] }
        var result: [String: String] = [:]
        // Docker formats Labels as comma-separated key=value pairs.
        // Config file values rarely contain commas, but split on `,` only when followed by `key=`.
        let parts = csv.split(separator: ",").map(String.init)
        var currentKey: String?
        var currentVal = ""

        for part in parts {
            if let eqIdx = part.firstIndex(of: "=") {
                if let prevKey = currentKey {
                    result[prevKey] = currentVal
                }
                let k = String(part[..<eqIdx]).trimmingCharacters(in: .whitespaces)
                let v = String(part[part.index(after: eqIdx)...])
                currentKey = k
                currentVal = v
            } else if currentKey != nil {
                currentVal += ",\(part)"
            }
        }
        if let prevKey = currentKey {
            result[prevKey] = currentVal
        }
        return result
    }

    public static func parsePortsString(_ portsString: String) -> [DockerPortMapping] {
        let trimmed = portsString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var mappings: [DockerPortMapping] = []
        var seenHostMappings = Set<String>()

        for rawToken in trimmed.split(separator: ",") {
            let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty else { continue }

            if let arrowRange = token.range(of: "->") {
                let hostPart = String(token[..<arrowRange.lowerBound])
                let containerPart = String(token[arrowRange.upperBound...])
                let (containerPort, proto) = parseContainerPortAndProto(containerPart)
                guard let containerPort else { continue }
                let (hostIP, hostPort) = parseHostIPAndPort(hostPart)

                let dedupeKey = "\(hostPort ?? -1)->\(containerPort)/\(proto)"
                // Prefer IPv4 / non-duplicate display when both 0.0.0.0:8080->80/tcp and [::]:8080->80/tcp appear
                if seenHostMappings.insert(dedupeKey).inserted {
                    mappings.append(DockerPortMapping(
                        hostIP: hostIP,
                        hostPort: hostPort,
                        containerPort: containerPort,
                        protocolName: proto
                    ))
                }
            } else {
                let (containerPort, proto) = parseContainerPortAndProto(token)
                guard let containerPort else { continue }
                let dedupeKey = "exposed:\(containerPort)/\(proto)"
                if seenHostMappings.insert(dedupeKey).inserted {
                    mappings.append(DockerPortMapping(
                        hostIP: nil,
                        hostPort: nil,
                        containerPort: containerPort,
                        protocolName: proto
                    ))
                }
            }
        }

        return mappings
    }

    private static func parseContainerPortAndProto(_ token: String) -> (Int?, String) {
        let parts = token.split(separator: "/")
        let portStr = parts.first.map(String.init) ?? token
        let proto = parts.count > 1 ? String(parts[1]) : "tcp"
        // Ignore port ranges like "8000-8010" for single clickable port if non-numeric, take first if range
        if let exact = Int(portStr) {
            return (exact, proto)
        }
        if let firstInRange = portStr.split(separator: "-").first.flatMap({ Int($0) }) {
            return (firstInRange, proto)
        }
        return (nil, proto)
    }

    private static func parseHostIPAndPort(_ hostPart: String) -> (String?, Int?) {
        guard let lastColon = hostPart.lastIndex(of: ":") else {
            return (nil, Int(hostPart))
        }
        let ip = String(hostPart[..<lastColon])
        let portStr = String(hostPart[hostPart.index(after: lastColon)...])
        let port = Int(portStr) ?? portStr.split(separator: "-").first.flatMap { Int($0) }
        return (ip.isEmpty ? nil : ip, port)
    }

    // MARK: - Stats (`docker stats --no-stream --format '{{json .}}'`)

    private struct RawDockerStats: Decodable {
        let ID: String?
        let Container: String?
        let Name: String?
        let CPUPerc: String?
        let MemUsage: String?
        let MemPerc: String?
        let NetIO: String?
        let BlockIO: String?
        let PIDs: String?
    }

    public static func parseStatsNDJSON(_ output: String) -> [DockerContainerStats] {
        let decoder = JSONDecoder()
        var stats: [DockerContainerStats] = []

        for line in output.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8) else {
                continue
            }
            guard let raw = try? decoder.decode(RawDockerStats.self, from: data) else { continue }
            let cid = raw.ID ?? raw.Container ?? ""
            guard !cid.isEmpty else { continue }
            stats.append(DockerContainerStats(
                containerID: cid,
                name: raw.Name ?? cid,
                cpuPercent: raw.CPUPerc ?? "0.00%",
                memUsage: raw.MemUsage ?? "0B / 0B",
                memPercent: raw.MemPerc ?? "0.00%",
                netIO: raw.NetIO ?? "0B / 0B",
                blockIO: raw.BlockIO ?? "0B / 0B",
                pids: raw.PIDs ?? "0"
            ))
        }
        return stats
    }

    // MARK: - Inspect (`docker inspect <id>`)

    public static func parseInspectJSON(_ data: Data) throws -> DockerContainerInspect {
        let rootAny = try JSONSerialization.jsonObject(with: data, options: [])
        let obj: [String: Any]
        if let arr = rootAny as? [[String: Any]], let first = arr.first {
            obj = first
        } else if let dict = rootAny as? [String: Any] {
            obj = dict
        } else {
            throw DockerError.invalidInput("Unexpected docker inspect JSON structure.")
        }

        let id = obj["Id"] as? String ?? ""
        let rawName = obj["Name"] as? String ?? ""
        let name = rawName.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let created = obj["Created"] as? String ?? ""

        let config = obj["Config"] as? [String: Any] ?? [:]
        let image = config["Image"] as? String ?? (obj["Image"] as? String ?? "")
        let workingDir = config["WorkingDir"] as? String ?? ""
        let labels = config["Labels"] as? [String: String] ?? [:]

        let entrypoint = config["Entrypoint"] as? [String] ?? []
        let cmd = config["Cmd"] as? [String] ?? []
        let fullCommand = entrypoint + cmd

        let rawEnv = config["Env"] as? [String] ?? []
        let envVars: [DockerEnvVar] = rawEnv.map { entry in
            if let idx = entry.firstIndex(of: "=") {
                return DockerEnvVar(
                    key: String(entry[..<idx]),
                    value: String(entry[entry.index(after: idx)...])
                )
            }
            return DockerEnvVar(key: entry, value: "")
        }

        let stateDict = obj["State"] as? [String: Any] ?? [:]
        let status = stateDict["Status"] as? String ?? ""

        let hostConfig = obj["HostConfig"] as? [String: Any] ?? [:]
        let restartDict = hostConfig["RestartPolicy"] as? [String: Any] ?? [:]
        let restartPolicy = restartDict["Name"] as? String ?? "no"

        let rawMounts = obj["Mounts"] as? [[String: Any]] ?? []
        let mounts: [DockerContainerMount] = rawMounts.map { m in
            DockerContainerMount(
                type: m["Type"] as? String ?? "bind",
                source: m["Source"] as? String ?? "",
                destination: m["Destination"] as? String ?? "",
                readWrite: m["RW"] as? Bool ?? true
            )
        }

        let netSettings = obj["NetworkSettings"] as? [String: Any] ?? [:]
        let rawNetworks = netSettings["Networks"] as? [String: [String: Any]] ?? [:]
        let networks: [DockerNetworkAttachment] = rawNetworks.keys.sorted().map { netName in
            let net = rawNetworks[netName] ?? [:]
            return DockerNetworkAttachment(
                name: netName,
                ipAddress: net["IPAddress"] as? String ?? "",
                gateway: net["Gateway"] as? String ?? "",
                macAddress: net["MacAddress"] as? String ?? ""
            )
        }

        let rawPorts = netSettings["Ports"] as? [String: Any] ?? [:]
        var ports: [DockerPortMapping] = []
        for containerKey in rawPorts.keys.sorted() {
            let (cPort, proto) = parseContainerPortAndProto(containerKey)
            guard let cPort else { continue }
            if let bindings = rawPorts[containerKey] as? [[String: Any]], !bindings.isEmpty {
                var seenHostPorts = Set<Int>()
                for b in bindings {
                    let hIP = b["HostIp"] as? String
                    let hPort = (b["HostPort"] as? String).flatMap(Int.init)
                    if let hPort {
                        if seenHostPorts.insert(hPort).inserted {
                            ports.append(DockerPortMapping(hostIP: hIP, hostPort: hPort, containerPort: cPort, protocolName: proto))
                        }
                    }
                }
            } else {
                ports.append(DockerPortMapping(hostIP: nil, hostPort: nil, containerPort: cPort, protocolName: proto))
            }
        }

        let prettyData = (try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? data
        let rawJSON = String(data: prettyData, encoding: .utf8) ?? ""

        return DockerContainerInspect(
            id: id,
            name: name,
            image: image,
            created: created,
            status: status,
            restartPolicy: restartPolicy,
            command: fullCommand,
            workingDir: workingDir,
            env: envVars,
            mounts: mounts,
            networks: networks,
            ports: ports,
            labels: labels,
            rawJSON: rawJSON
        )
    }

    // MARK: - Compose (`docker compose ls --format json`)

    private struct RawComposeLS: Decodable {
        let Name: String?
        let Status: String?
        let ConfigFiles: String?
    }

    public static func parseComposeListJSON(_ data: Data) -> [DockerComposeStack] {
        guard !data.isEmpty else { return [] }
        let decoder = JSONDecoder()
        var items: [RawComposeLS] = []

        if let arr = try? decoder.decode([RawComposeLS].self, from: data) {
            items = arr
        } else if let text = String(data: data, encoding: .utf8) {
            for line in text.components(separatedBy: .newlines) {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, trimmed.hasPrefix("{"), let ld = trimmed.data(using: .utf8) else { continue }
                if let item = try? decoder.decode(RawComposeLS.self, from: ld) {
                    items.append(item)
                }
            }
        }

        return items.compactMap { raw in
            guard let name = raw.Name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
                return nil
            }
            let files = (raw.ConfigFiles ?? "")
                .split(separator: ",")
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let workingDir = files.first.map { ($0 as NSString).deletingLastPathComponent } ?? ""
            let id = workingDir.isEmpty ? "daemon:\(name)" : standardizePath(workingDir)
            return DockerComposeStack(
                id: id,
                name: name,
                status: raw.Status ?? "",
                configFiles: files,
                workingDir: workingDir,
                source: .dockerDaemon,
                containers: []
            )
        }
    }

    public static func discoverComposeFiles(in directory: String) -> [String] {
        let fm = FileManager.default
        let stdDir = standardizePath(directory)
        var found: [String] = []
        for candidate in composeFileCandidates {
            let fullPath = (stdDir as NSString).appendingPathComponent(candidate)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: fullPath, isDirectory: &isDir), !isDir.boolValue {
                found.append(fullPath)
                break
            }
        }
        return found
    }

    public static func mergeComposeStacks(
        daemonStacks: [DockerComposeStack],
        containers: [DockerContainer],
        sites: [DetectedSite],
        customDirs: [String]
    ) -> [DockerComposeStack] {
        var byPath: [String: DockerComposeStack] = [:]
        var orderedKeys: [String] = []

        func insertOrUpdate(_ stack: DockerComposeStack) {
            let key = stack.workingDir.isEmpty ? stack.id : standardizePath(stack.workingDir)
            if var existing = byPath[key] {
                // Keep daemon status & name if daemon reported it, but promote source to Herdy Site when applicable
                let mergedSource: DockerComposeSource
                if case .herdySite = stack.source {
                    mergedSource = stack.source
                } else {
                    mergedSource = existing.source
                }
                let mergedFiles = existing.configFiles.isEmpty ? stack.configFiles : existing.configFiles
                let mergedStatus = existing.status.isEmpty ? stack.status : existing.status
                existing = DockerComposeStack(
                    id: key,
                    name: existing.name,
                    status: mergedStatus,
                    configFiles: mergedFiles,
                    workingDir: existing.workingDir.isEmpty ? stack.workingDir : existing.workingDir,
                    source: mergedSource,
                    containers: []
                )
                byPath[key] = existing
            } else {
                byPath[key] = DockerComposeStack(
                    id: key,
                    name: stack.name,
                    status: stack.status,
                    configFiles: stack.configFiles,
                    workingDir: stack.workingDir,
                    source: stack.source,
                    containers: []
                )
                orderedKeys.append(key)
            }
        }

        for stack in daemonStacks {
            insertOrUpdate(stack)
        }

        for site in sites {
            let files = discoverComposeFiles(in: site.path)
            guard !files.isEmpty else { continue }
            let stdDir = standardizePath(site.path)
            let projectName = ProjectDetector.sanitizeSlug(site.name)
            insertOrUpdate(DockerComposeStack(
                id: stdDir,
                name: projectName.isEmpty ? site.name : projectName,
                status: "Not started",
                configFiles: files,
                workingDir: stdDir,
                source: .herdySite(siteID: site.id, siteName: site.name),
                containers: []
            ))
        }

        for dir in customDirs {
            let stdDir = standardizePath(dir)
            let files = discoverComposeFiles(in: stdDir)
            guard !files.isEmpty else { continue }
            let folderName = URL(fileURLWithPath: stdDir).lastPathComponent
            insertOrUpdate(DockerComposeStack(
                id: stdDir,
                name: folderName.isEmpty ? "compose" : folderName,
                status: "Not started",
                configFiles: files,
                workingDir: stdDir,
                source: .customFolder,
                containers: []
            ))
        }

        // Attach containers to matching stacks
        return orderedKeys.compactMap { key -> DockerComposeStack? in
            guard let stack = byPath[key] else { return nil }
            let matchingContainers = containers.filter { container in
                if let workingDir = container.labels["com.docker.compose.project.working_dir"],
                   !stack.workingDir.isEmpty,
                   standardizePath(workingDir) == standardizePath(stack.workingDir) {
                    return true
                }
                if let project = container.composeProject, !project.isEmpty {
                    let folderSlug = URL(fileURLWithPath: stack.workingDir).lastPathComponent.lowercased()
                    return project.lowercased() == stack.name.lowercased() ||
                        (!folderSlug.isEmpty && project.lowercased() == folderSlug)
                }
                return false
            }

            let resolvedStatus: String
            if !matchingContainers.isEmpty {
                let running = matchingContainers.filter(\.state.isRunning).count
                resolvedStatus = running > 0
                    ? "running(\(running)/\(matchingContainers.count))"
                    : "exited(\(matchingContainers.count))"
            } else {
                resolvedStatus = stack.status
            }

            return DockerComposeStack(
                id: stack.id,
                name: stack.name,
                status: resolvedStatus,
                configFiles: stack.configFiles,
                workingDir: stack.workingDir,
                source: stack.source,
                containers: matchingContainers
            )
        }.sorted { lhs, rhs in
            if lhs.isRunning != rhs.isRunning { return lhs.isRunning }
            if lhs.source.isHerdySite != rhs.source.isHerdySite { return lhs.source.isHerdySite }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    // MARK: - Images (`docker images --format '{{json .}}'`)

    private struct RawDockerImage: Decodable {
        let ID: String?
        let Repository: String?
        let Tag: String?
        let Size: String?
        let CreatedSince: String?
        let CreatedAt: String?
    }

    public static func parseImagesNDJSON(_ output: String) -> [DockerImage] {
        let decoder = JSONDecoder()
        var images: [DockerImage] = []
        var seen = Set<String>()

        for line in output.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8) else { continue }
            guard let raw = try? decoder.decode(RawDockerImage.self, from: data),
                  let id = raw.ID, !id.isEmpty else { continue }
            let repo = raw.Repository ?? "<none>"
            let tag = raw.Tag ?? "<none>"
            let uniqueKey = "\(id):\(repo):\(tag)"
            guard seen.insert(uniqueKey).inserted else { continue }
            images.append(DockerImage(
                id: id,
                repository: repo,
                tag: tag,
                size: raw.Size ?? "",
                createdSince: raw.CreatedSince ?? "",
                createdAt: raw.CreatedAt ?? ""
            ))
        }
        return images
    }

    // MARK: - Volumes (`docker volume ls --format '{{json .}}'`)

    private struct RawDockerVolume: Decodable {
        let Name: String?
        let Driver: String?
        let Mountpoint: String?
        let Scope: String?
        let CreatedAt: String?
    }

    public static func parseVolumesNDJSON(_ output: String) -> [DockerVolume] {
        let decoder = JSONDecoder()
        var volumes: [DockerVolume] = []

        for line in output.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8) else { continue }
            guard let raw = try? decoder.decode(RawDockerVolume.self, from: data),
                  let name = raw.Name, !name.isEmpty else { continue }
            volumes.append(DockerVolume(
                name: name,
                driver: raw.Driver ?? "local",
                mountpoint: raw.Mountpoint ?? "",
                scope: raw.Scope ?? "local",
                createdAt: raw.CreatedAt ?? ""
            ))
        }
        return volumes.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: - Networks (`docker network ls --format '{{json .}}'`)

    private struct RawDockerNetwork: Decodable {
        let ID: String?
        let Name: String?
        let Driver: String?
        let Scope: String?
    }

    public static func parseNetworksNDJSON(_ output: String) -> [DockerNetwork] {
        let decoder = JSONDecoder()
        var networks: [DockerNetwork] = []

        for line in output.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8) else { continue }
            guard let raw = try? decoder.decode(RawDockerNetwork.self, from: data),
                  let id = raw.ID, let name = raw.Name, !name.isEmpty else { continue }
            networks.append(DockerNetwork(
                id: id,
                name: name,
                driver: raw.Driver ?? "",
                scope: raw.Scope ?? "local"
            ))
        }
        return networks.sorted { lhs, rhs in
            if lhs.isBuiltIn != rhs.isBuiltIn { return !lhs.isBuiltIn }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    // MARK: - Command Builders

    public static func buildRunArguments(for request: DockerRunContainerRequest) throws -> [String] {
        let image = request.image.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !image.isEmpty else {
            throw DockerError.invalidInput("Image name is required (for example: nginx:alpine).")
        }

        var args: [String] = ["run"]
        if request.detach {
            args.append("-d")
        }

        let name = request.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty {
            args.append(contentsOf: ["--name", name])
        }

        let restart = request.restartPolicy.trimmingCharacters(in: .whitespacesAndNewlines)
        if !restart.isEmpty && restart != "no" {
            args.append(contentsOf: ["--restart", restart])
        }

        for port in request.ports {
            let h = port.hostPort.trimmingCharacters(in: .whitespacesAndNewlines)
            let c = port.containerPort.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !c.isEmpty else { continue }
            let proto = port.protocolName.trimmingCharacters(in: .whitespacesAndNewlines)
            let suffix = proto.isEmpty || proto == "tcp" ? "" : "/\(proto)"
            if h.isEmpty {
                args.append(contentsOf: ["-p", "\(c)\(suffix)"])
            } else {
                args.append(contentsOf: ["-p", "\(h):\(c)\(suffix)"])
            }
        }

        for env in request.env {
            let k = env.key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !k.isEmpty else { continue }
            args.append(contentsOf: ["-e", "\(k)=\(env.value)"])
        }

        for volume in request.volumes {
            let host = volume.hostPath.trimmingCharacters(in: .whitespacesAndNewlines)
            let container = volume.containerPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !host.isEmpty, !container.isEmpty else { continue }
            let expandedHost = NSString(string: host).expandingTildeInPath
            let spec = volume.readOnly ? "\(expandedHost):\(container):ro" : "\(expandedHost):\(container)"
            args.append(contentsOf: ["-v", spec])
        }

        args.append(image)
        return args
    }

    public static func buildShellTerminalCommand(
        dockerBinary: String,
        socketPath: String,
        containerID: String
    ) -> String {
        let hostEnv = shellSingleQuote("unix://\(socketPath)")
        let bin = shellSingleQuote(dockerBinary)
        let cid = shellSingleQuote(containerID)
        return "DOCKER_HOST=\(hostEnv) \(bin) exec -it \(cid) sh -c 'command -v bash >/dev/null 2>&1 && exec bash || exec sh'"
    }

    private static func shellSingleQuote(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }

    private static func standardizePath(_ path: String) -> String {
        let expanded = NSString(string: path).expandingTildeInPath
        return URL(fileURLWithPath: expanded).standardizedFileURL.path
    }
}
