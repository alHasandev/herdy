import HerdyCore
import SwiftUI

struct DBInspectorPaneView: View {
    @ObservedObject var dbViewModel: HerdyDBViewModel
    @State private var selectedTab: Int = 0 // 0=Info, 1=DDL/Raw

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Information")
                    .font(.headline)
                Spacer()
                Picker("", selection: $selectedTab) {
                    Text("Info").tag(0)
                    Text("DDL").tag(1)
                }
                .pickerStyle(.segmented)
                .frame(width: 110)
            }
            .padding(.horizontal, 12)
            .frame(height: DBPaneLayout.headerHeight)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch dbViewModel.inspectorTarget {
                    case .table(let connID, let db, let schema, let table):
                        if selectedTab == 1 {
                            ddlSection(ddl: dbViewModel.inspectedTableStructure?.createDDL ?? "")
                        } else {
                            tableInfoSection(connID: connID, database: db, schema: schema, table: table)
                        }

                    case .redisKey(let connID, let dbIndex, let key):
                        redisKeySection(connID: connID, dbIndex: dbIndex, key: key)

                    case .connection(let connID):
                        connectionSection(connID: connID)

                    case .none:
                        if let connID = dbViewModel.selectedConnectionID {
                            connectionSection(connID: connID)
                        } else {
                            Text("Select a connection, table, or Redis key to view metadata and DDL.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(12)
            }
        }
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.35))
    }

    @ViewBuilder
    private func connectionSection(connID: String) -> some View {
        if let conn = dbViewModel.connection(for: connID) {
            InspectorGroup(title: "Connection") {
                InspectorRow(label: "Name", value: conn.name)
                InspectorRow(label: "Engine", value: conn.engine.displayName)
                InspectorRow(label: "Host", value: "\(conn.host):\(conn.port)")
                if !conn.username.isEmpty {
                    InspectorRow(label: "User", value: conn.username)
                }
                if let ver = dbViewModel.serverVersions[connID] {
                    InspectorRow(label: "Version", value: ver)
                }
                if let svc = dbViewModel.managedService(for: connID) {
                    InspectorRow(label: "Source", value: "Herdy Managed Service")
                    if let paths = dbViewModel.appViewModel?.herdyPaths {
                        let resolved = ServiceCatalog.resolveDataDirectory(for: svc, paths: paths)
                        InspectorRow(label: "Data Dir", value: svc.usesCustomDataDirectory ? resolved : "Isolated (\(resolved))")
                    }
                } else if let det = dbViewModel.detectedService(for: connID) {
                    InspectorRow(label: "Source", value: "Detected (\(det.source), PID \(det.pid))")
                    if let dir = det.dataDirectory {
                        InspectorRow(label: "Data Dir", value: dir)
                    }
                } else {
                    InspectorRow(label: "Source", value: conn.isManagedByHerdy ? "Herdy Managed Service" : "Saved Connection")
                }
            }

            if let ssh = conn.sshTunnel, ssh.isActive {
                InspectorGroup(title: "SSH Tunnel") {
                    InspectorRow(label: "SSH Host", value: ssh.summaryLabel)
                    InspectorRow(label: "Auth", value: ssh.authMethod.displayName)
                    if ssh.authMethod == .privateKey, !ssh.privateKeyPath.isEmpty {
                        InspectorRow(label: "Key", value: ssh.privateKeyPath)
                    }
                    if !ssh.jumpHost.isEmpty {
                        InspectorRow(label: "Jump Host", value: ssh.jumpHost)
                    }
                    if let localPort = dbViewModel.activeSSHTunnelPorts[connID] {
                        InspectorRow(label: "Tunnel", value: "Active (127.0.0.1:\(localPort))")
                    } else {
                        InspectorRow(label: "Tunnel", value: "Idle")
                    }
                }
            }

            if conn.engine == .redis, let info = dbViewModel.redisServerInfoByConnection[connID] {
                InspectorGroup(title: "Redis Server") {
                    InspectorRow(label: "Memory", value: info.usedMemoryHuman)
                    InspectorRow(label: "Clients", value: "\(info.connectedClients)")
                    InspectorRow(label: "Ops/sec", value: "\(info.instantaneousOpsPerSec)")
                    if let hr = info.hitRatePercent {
                        InspectorRow(label: "Hit Rate", value: String(format: "%.1f%%", hr))
                    }
                    InspectorRow(label: "Uptime", value: "\(info.uptimeSeconds)s")
                }
            }
        }
    }

    @ViewBuilder
    private func tableInfoSection(connID: String, database: String, schema: String?, table: String) -> some View {
        InspectorGroup(title: "Table Metadata") {
            InspectorRow(label: "Table", value: table)
            InspectorRow(label: "Database", value: database)
            if let schema {
                InspectorRow(label: "Schema", value: schema)
            }
            if let st = dbViewModel.inspectedTableStructure, st.tableName == table {
                InspectorRow(label: "Columns", value: "\(st.columns.count)")
                InspectorRow(label: "Indexes", value: "\(st.indexes.count)")
                InspectorRow(label: "Foreign Keys", value: "\(st.foreignKeys.count)")
            }
        }

        if let st = dbViewModel.inspectedTableStructure, st.tableName == table {
            InspectorGroup(title: "Columns") {
                ForEach(st.columns) { col in
                    HStack {
                        if col.isPrimaryKey {
                            Image(systemName: "key.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(.orange)
                        }
                        Text(col.name)
                            .font(.caption.monospaced())
                        Spacer()
                        Text(col.dataType)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func redisKeySection(connID: String, dbIndex: Int, key: String) -> some View {
        InspectorGroup(title: "Redis Key") {
            InspectorRow(label: "Key", value: key)
            InspectorRow(label: "DB", value: "db\(dbIndex)")
            if let detail = dbViewModel.inspectedRedisKey, detail.key == key {
                InspectorRow(label: "Type", value: detail.type.displayName)
                InspectorRow(label: "TTL", value: detail.ttlSeconds < 0 ? "No Expiry" : "\(detail.ttlSeconds)s")
                if let enc = detail.encoding {
                    InspectorRow(label: "Encoding", value: enc)
                }
            }
        }
    }

    @ViewBuilder
    private func ddlSection(ddl: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("CREATE DDL")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Copy") {
                    dbViewModel.appViewModel?.copyToClipboard(ddl)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(ddl.isEmpty)
            }

            Text(ddl.isEmpty ? "Select a table to inspect its DDL." : ddl)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.black.opacity(0.05))
                .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }
}

private struct InspectorGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 5) {
                content
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .windowBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }
}

private struct InspectorRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .top) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 72, alignment: .leading)
            Text(value)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
