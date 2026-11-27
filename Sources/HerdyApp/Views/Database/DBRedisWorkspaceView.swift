import HerdyCore
import SwiftUI

struct DBRedisWorkspaceView: View {
    @ObservedObject var dbViewModel: HerdyDBViewModel
    @ObservedObject var state: RedisWorkspaceTabState
    let tabID: UUID
    let connection: DatabaseConnectionConfig

    @State private var showAddKeySheet = false
    @State private var showFlushConfirm = false
    @State private var invalidateTargetPrefix: String?

    var body: some View {
        VStack(spacing: 0) {
            // Top Redis Workspace Bar
            workspaceToolbar

            Divider()

            switch state.mode {
            case .allKeys:
                allKeysView
            case .cache:
                cacheInspectorView
            case .queues:
                queueInspectorView
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .sheet(isPresented: $showAddKeySheet) {
            AddRedisKeySheet(
                dbViewModel: dbViewModel,
                connection: connection,
                dbIndex: state.dbIndex,
                onCreated: { reload(appendMore: false) }
            )
        }
        .confirmationDialog("Flush db\(state.dbIndex)?", isPresented: $showFlushConfirm, titleVisibility: .visible) {
            Button("Flush All Keys in db\(state.dbIndex)", role: .destructive) {
                Task {
                    try? await dbViewModel.dbManager.redis.flushDB(connection, db: state.dbIndex)
                    state.selectedKeyName = nil
                    state.selectedKeyDetail = nil
                    reload(appendMore: false)
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(
            "Invalidate cache prefix '\(invalidateTargetPrefix ?? "")'?",
            isPresented: Binding(get: { invalidateTargetPrefix != nil }, set: { if !$0 { invalidateTargetPrefix = nil } }),
            titleVisibility: .visible
        ) {
            if let prefix = invalidateTargetPrefix {
                Button("Delete All Matching Keys", role: .destructive) {
                    Task {
                        let removed = try? await RedisCacheQueueAnalyzer.invalidateCachePrefix(
                            client: dbViewModel.dbManager.redis,
                            config: connection,
                            db: state.dbIndex,
                            prefix: prefix
                        )
                        dbViewModel.statusMessage = "Invalidated \(removed ?? 0) key(s) under '\(prefix)'"
                        invalidateTargetPrefix = nil
                        reload(appendMore: false)
                    }
                }
                Button("Cancel", role: .cancel) { invalidateTargetPrefix = nil }
            }
        }
    }

    // MARK: - Mode 1: All Keys (Navicat Redis Tree View & Grid View + 6-Type Editor)

    private var workspaceToolbar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                modePicker(width: 220)
                redisDBPicker(width: 110)
                redisServerStats
                Spacer(minLength: 8)
                addKeyButton(compact: false)
                workspaceRefreshButton
            }

            HStack(spacing: 6) {
                modePicker(width: 195)
                redisDBPicker(width: 96)
                Spacer(minLength: 6)
                addKeyButton(compact: true)
                workspaceRefreshButton
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    modePicker(width: 195)
                    redisDBPicker(width: 96)
                    redisServerStats
                    addKeyButton(compact: true)
                    workspaceRefreshButton
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }

    private func modePicker(width: CGFloat) -> some View {
        Picker("Mode", selection: $state.mode) {
            ForEach(RedisWorkspaceMode.allCases) { mode in
                Text(mode.rawValue).tag(mode)
            }
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .frame(width: width)
    }

    private func redisDBPicker(width: CGFloat) -> some View {
        Picker("DB", selection: $state.dbIndex) {
            ForEach(0..<16, id: \.self) { idx in
                let count = state.serverInfo?.databases.first(where: { $0.dbIndex == idx })?.keyCount ?? 0
                Text("db\(idx) (\(count))").tag(idx)
            }
        }
        .labelsHidden()
        .frame(width: width)
        .help("Redis Database")
        .onChange(of: state.dbIndex) { _, _ in
            reload(appendMore: false)
        }
    }

    @ViewBuilder
    private var redisServerStats: some View {
        if let info = state.serverInfo {
            HStack(spacing: 10) {
                Label(info.usedMemoryHuman, systemImage: "memorychip")
                Label("\(info.connectedClients) clients", systemImage: "person.2")
                if let hr = info.hitRatePercent {
                    Label(String(format: "%.1f%% hit", hr), systemImage: "bolt")
                }
            }
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    @ViewBuilder
    private func addKeyButton(compact: Bool) -> some View {
        let btn = Button {
            showAddKeySheet = true
        } label: {
            Label("Add Key", systemImage: "plus")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
        if compact {
            btn.labelStyle(.iconOnly).help("Add Key")
        } else {
            btn
        }
    }

    private var workspaceRefreshButton: some View {
        Button {
            reload(appendMore: false)
        } label: {
            Image(systemName: "arrow.clockwise")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
        .help("Refresh")
    }

    private var allKeysFilterBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                patternFilterField
                    .frame(minWidth: 140)
                typeFilterPicker(width: 120, compact: false)
                treeViewPicker(width: 72)
                fetchMoreButton
                flushDBButton
            }

            HStack(spacing: 6) {
                patternFilterField
                    .frame(minWidth: 100)
                typeFilterPicker(width: 96, compact: true)
                treeViewPicker(width: 64)
                fetchMoreButton
                flushDBButton
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    patternFilterField
                        .frame(width: 160)
                    typeFilterPicker(width: 96, compact: true)
                    treeViewPicker(width: 64)
                    fetchMoreButton
                    flushDBButton
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.5))
    }

    private var patternFilterField: some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("Pattern (e.g. user:*, *cache*)", text: $state.pattern)
                .textFieldStyle(.plain)
                .font(.callout.monospaced())
                .onSubmit { reload(appendMore: false) }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.secondary.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    @ViewBuilder
    private func typeFilterPicker(width: CGFloat, compact: Bool) -> some View {
        let picker = Picker("Type", selection: $state.typeFilter) {
            Text("All Types").tag(Optional<RedisKeyType>.none)
            ForEach(RedisKeyType.allCases.filter { $0 != .unknown }) { t in
                Text(t.displayName).tag(Optional(t))
            }
        }
        .onChange(of: state.typeFilter) { _, _ in reload(appendMore: false) }
        if compact {
            picker.labelsHidden().frame(width: width).help("Key Type Filter")
        } else {
            picker.frame(width: width)
        }
    }

    private func treeViewPicker(width: CGFloat) -> some View {
        Picker("View", selection: $state.isTreeView) {
            Image(systemName: "list.bullet.indent").tag(true)
            Image(systemName: "tablecells").tag(false)
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .frame(width: width)
        .help("Tree / List View")
    }

    @ViewBuilder
    private var fetchMoreButton: some View {
        if state.nextCursor != "0" {
            Button("Fetch More") {
                reload(appendMore: true)
            }
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    private var flushDBButton: some View {
        Button("Flush DB", role: .destructive) {
            showFlushConfirm = true
        }
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var allKeysView: some View {
        VStack(spacing: 0) {
            allKeysFilterBar

            Divider()

            HSplitView {
                // Left Keys List / Tree
                Group {
                    if state.keys.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "key")
                                .font(.title)
                                .foregroundStyle(.secondary)
                            Text("No keys matching '\(state.pattern)' in db\(state.dbIndex)")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if state.isTreeView {
                        let tree = RedisCacheQueueAnalyzer.buildNamespaceTree(keys: state.keys)
                        List(selection: $state.selectedKeyName) {
                            ForEach(tree) { node in
                                RedisTreeNodeRow(
                                    node: node,
                                    selectedKey: state.selectedKeyName,
                                    onSelectKey: { key in selectKey(key) }
                                )
                            }
                        }
                        .listStyle(.sidebar)
                    } else {
                        List(state.keys, selection: $state.selectedKeyName) { item in
                            HStack(spacing: 6) {
                                RedisTypeBadge(type: item.type)
                                Text(item.key)
                                    .font(.caption.monospaced())
                                    .lineLimit(1)
                                Spacer()
                                Text(item.ttlDisplay)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            .tag(item.key)
                            .contentShape(Rectangle())
                            .onTapGesture { selectKey(item.key) }
                        }
                    }
                }
                .frame(minWidth: 180, idealWidth: 260)
                .clipped()

                // Right Key Detail Editor
                Group {
                    if state.isLoadingDetail {
                        ProgressView("Loading key…")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if let detail = state.selectedKeyDetail {
                        RedisKeyDetailEditor(
                            dbViewModel: dbViewModel,
                            connection: connection,
                            dbIndex: state.dbIndex,
                            detail: detail,
                            onRefreshKey: { selectKey($0) },
                            onDeletedKey: {
                                state.selectedKeyName = nil
                                state.selectedKeyDetail = nil
                                reload(appendMore: false)
                            }
                        )
                    } else {
                        Text("Select a Redis key to inspect and edit its value and TTL.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(minWidth: 220, maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            }
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Mode 2: Cache Inspector

    private var cacheInspectorView: some View {
        HSplitView {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("Cache & Namespace Groups (\(state.cacheGroups.count))")
                        .font(.headline)
                        .lineLimit(1)
                    Spacer()
                }
                .padding(10)
                Divider()

                List(state.cacheGroups, selection: $state.selectedCachePrefix) { group in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(group.prefix)
                                .font(.callout.monospaced().weight(.semibold))
                            Text("\(group.keyCount) key(s) · ~\(group.totalSizeBytes) bytes")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Invalidate", role: .destructive) {
                            invalidateTargetPrefix = group.prefix
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    .tag(group.prefix)
                }
            }
            .frame(minWidth: 180, idealWidth: 260)
            .clipped()

            VStack(alignment: .leading, spacing: 0) {
                let activeGroup = state.cacheGroups.first(where: { $0.prefix == state.selectedCachePrefix }) ?? state.cacheGroups.first
                if let group = activeGroup {
                    HStack {
                        Text("Keys in '\(group.prefix)'")
                            .font(.headline)
                            .lineLimit(1)
                        Spacer()
                        Text("\(group.keyCount) keys")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    .padding(10)
                    Divider()

                    List(group.keys) { item in
                        HStack {
                            RedisTypeBadge(type: item.type)
                            Text(item.key)
                                .font(.caption.monospaced())
                                .lineLimit(1)
                            Spacer()
                            Text("TTL: \(item.ttlDisplay)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                            Button("Inspect") {
                                state.mode = .allKeys
                                selectKey(item.key)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }
                } else {
                    Text("No keys found in db\(state.dbIndex).")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(minWidth: 220, maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Mode 3: Queue Inspector (Laravel / Horizon / General Redis Queues)

    private var queueInspectorView: some View {
        HSplitView {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("Detected Queues (\(state.queues.count))")
                        .font(.headline)
                        .lineLimit(1)
                    Spacer()
                }
                .padding(10)
                Divider()

                if state.queues.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "tray.2")
                            .font(.title)
                            .foregroundStyle(.secondary)
                        Text("No Redis queues (`queues:<name>`) detected in db\(state.dbIndex).")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(state.queues, selection: Binding(
                        get: { state.selectedQueue?.id },
                        set: { id in
                            if let q = state.queues.first(where: { $0.id == id }) {
                                Task { await dbViewModel.loadQueueJobs(tabID: tabID, connection: connection, queue: q) }
                            }
                        }
                    )) { q in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(q.name)
                                    .font(.callout.weight(.semibold))
                                Spacer()
                                Button("Clear", role: .destructive) {
                                    Task {
                                        try? await RedisCacheQueueAnalyzer.clearQueue(
                                            client: dbViewModel.dbManager.redis,
                                            config: connection,
                                            db: state.dbIndex,
                                            queue: q
                                        )
                                        reload(appendMore: false)
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                            HStack(spacing: 8) {
                                QueueBadge(label: "Pending", count: q.pendingCount, color: .blue)
                                QueueBadge(label: "Delayed", count: q.delayedCount, color: .orange)
                                QueueBadge(label: "Reserved", count: q.reservedCount, color: .purple)
                            }
                        }
                        .padding(.vertical, 4)
                        .tag(q.id)
                    }
                }
            }
            .frame(minWidth: 170, idealWidth: 240)
            .clipped()

            // Jobs List & Payload Inspector
            VStack(spacing: 0) {
                if let queue = state.selectedQueue {
                    queueHeaderBar(queue: queue)
                    Divider()

                    HSplitView {
                        if state.queueJobs.isEmpty {
                            Text("No jobs in \(state.selectedBucket.displayName.lowercased()) bucket.")
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            List(state.queueJobs, selection: Binding(
                                get: { state.selectedJob?.id },
                                set: { id in state.selectedJob = state.queueJobs.first(where: { $0.id == id }) }
                            )) { job in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(job.displayName)
                                        .font(.callout.weight(.medium))
                                        .lineLimit(1)
                                    HStack(spacing: 8) {
                                        if let att = job.attempts {
                                            Text("Attempts: \(att)")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                        if let dt = job.availableAt {
                                            Text(dt.formatted(date: .abbreviated, time: .standard))
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        } else {
                                            Text("#\(job.indexOrScore)")
                                                .font(.caption2.monospaced())
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                .tag(job.id)
                            }
                        }

                        // Job Payload Detail
                        if let job = state.selectedJob {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(job.displayName)
                                            .font(.headline)
                                        if let uuid = job.uuid {
                                            Text("UUID: \(uuid)")
                                                .font(.caption.monospaced())
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    if job.bucket == .delayed {
                                        Button("Promote to Pending") {
                                            Task {
                                                try? await RedisCacheQueueAnalyzer.promoteDelayedJob(
                                                    client: dbViewModel.dbManager.redis,
                                                    config: connection,
                                                    db: state.dbIndex,
                                                    queue: queue,
                                                    job: job
                                                )
                                                reload(appendMore: false)
                                            }
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .controlSize(.small)
                                    }
                                    Button("Delete Job", role: .destructive) {
                                        Task {
                                            try? await RedisCacheQueueAnalyzer.deleteQueueJob(
                                                client: dbViewModel.dbManager.redis,
                                                config: connection,
                                                db: state.dbIndex,
                                                queue: queue,
                                                job: job
                                            )
                                            reload(appendMore: false)
                                        }
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }

                                ScrollView {
                                    Text(job.prettyJSON ?? job.rawPayload)
                                        .font(.caption.monospaced())
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(10)
                                }
                                .background(Color.black.opacity(0.05))
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                            }
                            .padding(12)
                            .frame(minWidth: 140)
                            .clipped()
                        }
                    }
                } else {
                    Text("Select a queue on the left to inspect its jobs.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(minWidth: 240, maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
    }

    private func queueHeaderBar(queue: RedisQueueSummary) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                Text("Queue: \(queue.name)")
                    .font(.headline)
                    .lineLimit(1)
                Spacer(minLength: 8)
                queueBucketPicker(queue: queue)
                    .frame(width: 210)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Queue: \(queue.name)")
                    .font(.headline)
                    .lineLimit(1)
                queueBucketPicker(queue: queue)
                    .frame(maxWidth: .infinity)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Text("Queue: \(queue.name)")
                        .font(.headline)
                        .lineLimit(1)
                    queueBucketPicker(queue: queue)
                        .frame(width: 190)
                }
            }
        }
        .padding(10)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }

    private func queueBucketPicker(queue: RedisQueueSummary) -> some View {
        Picker("Bucket", selection: $state.selectedBucket) {
            ForEach(RedisQueueBucket.allCases) { b in
                Text(b.displayName).tag(b)
            }
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .onChange(of: state.selectedBucket) { _, _ in
            Task { await dbViewModel.loadQueueJobs(tabID: tabID, connection: connection, queue: queue) }
        }
    }

    private func reload(appendMore: Bool) {
        Task {
            await dbViewModel.reloadRedisWorkspace(tabID: tabID, connection: connection, appendMore: appendMore)
        }
    }

    private func selectKey(_ key: String) {
        Task {
            await dbViewModel.loadRedisKeyDetail(tabID: tabID, connection: connection, key: key)
        }
    }
}

// MARK: - Subviews

private struct RedisTreeNodeRow: View {
    let node: RedisNamespaceNode
    let selectedKey: String?
    let onSelectKey: (String) -> Void
    @State private var expanded = true

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            ForEach(node.children) { child in
                RedisTreeNodeRow(node: child, selectedKey: selectedKey, onSelectKey: onSelectKey)
            }
            ForEach(node.keys) { item in
                HStack(spacing: 6) {
                    RedisTypeBadge(type: item.type)
                    Text(item.key.components(separatedBy: ":").last ?? item.key)
                        .font(.caption.monospaced())
                        .lineLimit(1)
                    Spacer()
                    Text(item.ttlDisplay)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
                .padding(.horizontal, 4)
                .background(selectedKey == item.key ? Color.accentColor.opacity(0.18) : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
                .onTapGesture { onSelectKey(item.key) }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "folder.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                Text(node.name)
                    .font(.caption.weight(.semibold))
                Spacer()
                Text("\(node.totalKeyCount)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct RedisTypeBadge: View {
    let type: RedisKeyType

    private var color: Color {
        switch type {
        case .string: return .blue
        case .hash: return .purple
        case .list: return .green
        case .set: return .orange
        case .zset: return .pink
        case .stream: return .teal
        case .unknown: return .gray
        }
    }

    var body: some View {
        Text(type.badgeText)
            .font(.system(size: 9, weight: .bold, design: .monospaced))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(color.opacity(0.16))
            .foregroundStyle(color)
            .clipShape(RoundedRectangle(cornerRadius: 3))
    }
}

private struct QueueBadge: View {
    let label: String
    let count: Int
    let color: Color

    var body: some View {
        Text("\(label): \(count)")
            .font(.caption2.monospaced())
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.14))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }
}

private struct RedisKeyDetailEditor: View {
    @ObservedObject var dbViewModel: HerdyDBViewModel
    let connection: DatabaseConnectionConfig
    let dbIndex: Int
    let detail: RedisKeyDetail
    let onRefreshKey: (String) -> Void
    let onDeletedKey: () -> Void

    @State private var keyNameInput: String = ""
    @State private var ttlInput: String = ""
    @State private var stringDraft: String = ""
    @State private var showFormattedPreview = false

    // Collection add inputs
    @State private var newFieldA: String = ""
    @State private var newFieldB: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header: Rename + TTL + Delete
            keyDetailHeader
                .controlSize(.small)

            Divider()

            // Type-specific editor
            switch detail.type {
            case .string:
                stringEditorToolbar

                if showFormattedPreview {
                    let parsed = RedisCacheQueueAnalyzer.formatReadablePayload(stringDraft)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Detected Format: \(parsed.formatLabel)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ScrollView {
                            Text(parsed.formatted)
                                .font(.body.monospaced())
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8)
                        }
                        .background(Color.black.opacity(0.04))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                } else {
                    TextEditor(text: $stringDraft)
                        .font(.body.monospaced())
                        .border(Color.secondary.opacity(0.25))
                }

            case .hash:
                HStack(spacing: 6) {
                    TextField("Field", text: $newFieldA).textFieldStyle(.roundedBorder)
                    TextField("Value", text: $newFieldB).textFieldStyle(.roundedBorder)
                    Button("Set Field") {
                        Task {
                            try? await dbViewModel.dbManager.redis.setHashField(connection, db: dbIndex, key: detail.key, field: newFieldA, value: newFieldB)
                            newFieldA = ""; newFieldB = ""
                            onRefreshKey(detail.key)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(newFieldA.isEmpty)
                }
                List(detail.hashFields) { item in
                    HStack {
                        Text(item.field).font(.caption.monospaced().bold()).frame(width: 160, alignment: .leading)
                        Text(item.value).font(.caption.monospaced()).textSelection(.enabled)
                        Spacer()
                        Button(role: .destructive) {
                            Task {
                                try? await dbViewModel.dbManager.redis.deleteHashField(connection, db: dbIndex, key: detail.key, field: item.field)
                                onRefreshKey(detail.key)
                            }
                        } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                    }
                }

            case .list:
                HStack(spacing: 6) {
                    TextField("New item value", text: $newFieldA).textFieldStyle(.roundedBorder)
                    Button("LPUSH") {
                        Task {
                            try? await dbViewModel.dbManager.redis.listPush(connection, db: dbIndex, key: detail.key, value: newFieldA, atHead: true)
                            newFieldA = ""
                            onRefreshKey(detail.key)
                        }
                    }
                    Button("RPUSH") {
                        Task {
                            try? await dbViewModel.dbManager.redis.listPush(connection, db: dbIndex, key: detail.key, value: newFieldA, atHead: false)
                            newFieldA = ""
                            onRefreshKey(detail.key)
                        }
                    }
                }
                .controlSize(.small)
                List(Array(detail.listItems.enumerated()), id: \.offset) { idx, val in
                    HStack {
                        Text("\(idx)").font(.caption2.monospaced()).foregroundStyle(.secondary).frame(width: 36, alignment: .trailing)
                        Text(val).font(.caption.monospaced()).textSelection(.enabled)
                        Spacer()
                        Button(role: .destructive) {
                            Task {
                                try? await dbViewModel.dbManager.redis.listRemove(connection, db: dbIndex, key: detail.key, value: val, count: 1)
                                onRefreshKey(detail.key)
                            }
                        } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                    }
                }

            case .set:
                HStack(spacing: 6) {
                    TextField("New member", text: $newFieldA).textFieldStyle(.roundedBorder)
                    Button("SADD") {
                        Task {
                            try? await dbViewModel.dbManager.redis.setAdd(connection, db: dbIndex, key: detail.key, member: newFieldA)
                            newFieldA = ""
                            onRefreshKey(detail.key)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                List(detail.setMembers, id: \.self) { member in
                    HStack {
                        Text(member).font(.caption.monospaced()).textSelection(.enabled)
                        Spacer()
                        Button(role: .destructive) {
                            Task {
                                try? await dbViewModel.dbManager.redis.setRemove(connection, db: dbIndex, key: detail.key, member: member)
                                onRefreshKey(detail.key)
                            }
                        } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                    }
                }

            case .zset:
                HStack(spacing: 6) {
                    TextField("Member", text: $newFieldA).textFieldStyle(.roundedBorder)
                    TextField("Score", text: $newFieldB).textFieldStyle(.roundedBorder).frame(width: 90)
                    Button("ZADD") {
                        Task {
                            let score = Double(newFieldB) ?? 0
                            try? await dbViewModel.dbManager.redis.zsetAdd(connection, db: dbIndex, key: detail.key, score: score, member: newFieldA)
                            newFieldA = ""; newFieldB = ""
                            onRefreshKey(detail.key)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                List(detail.zsetMembers) { item in
                    HStack {
                        Text(String(item.score)).font(.caption.monospaced()).foregroundStyle(.orange).frame(width: 110, alignment: .leading)
                        Text(item.member).font(.caption.monospaced()).textSelection(.enabled)
                        Spacer()
                        Button(role: .destructive) {
                            Task {
                                try? await dbViewModel.dbManager.redis.zsetRemove(connection, db: dbIndex, key: detail.key, member: item.member)
                                onRefreshKey(detail.key)
                            }
                        } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                    }
                }

            case .stream:
                HStack(spacing: 6) {
                    TextField("Field", text: $newFieldA).textFieldStyle(.roundedBorder)
                    TextField("Value", text: $newFieldB).textFieldStyle(.roundedBorder)
                    Button("XADD *") {
                        Task {
                            try? await dbViewModel.dbManager.redis.streamAdd(connection, db: dbIndex, key: detail.key, fields: [RedisHashField(field: newFieldA, value: newFieldB)])
                            newFieldA = ""; newFieldB = ""
                            onRefreshKey(detail.key)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                List(detail.streamEntries) { entry in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(entry.id).font(.caption.monospaced().bold())
                            Spacer()
                            Button(role: .destructive) {
                                Task {
                                    try? await dbViewModel.dbManager.redis.streamDelete(connection, db: dbIndex, key: detail.key, entryID: entry.id)
                                    onRefreshKey(detail.key)
                                }
                            } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                        }
                        ForEach(entry.fields) { f in
                            Text("\(f.field): \(f.value)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                }

            case .unknown:
                Text("Key no longer exists or has unsupported type.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(12)
        .onAppear { syncDrafts() }
        .onChange(of: detail) { _, _ in syncDrafts() }
    }

    private var keyDetailHeader: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                RedisTypeBadge(type: detail.type)
                keyNameField.frame(minWidth: 100)
                renameButton
                ttlControls
                deleteKeyButton
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    RedisTypeBadge(type: detail.type)
                    keyNameField.frame(minWidth: 80)
                    renameButton
                }
                HStack(spacing: 6) {
                    ttlControls
                    Spacer(minLength: 6)
                    deleteKeyButton
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    RedisTypeBadge(type: detail.type)
                    keyNameField.frame(width: 140)
                    renameButton
                    ttlControls
                    deleteKeyButton
                }
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }

    private var keyNameField: some View {
        TextField("Key", text: $keyNameInput)
            .textFieldStyle(.roundedBorder)
            .font(.callout.monospaced())
    }

    private var renameButton: some View {
        Button("Rename") {
            Task {
                let newName = keyNameInput.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !newName.isEmpty, newName != detail.key else { return }
                try? await dbViewModel.dbManager.redis.renameKey(connection, db: dbIndex, oldKey: detail.key, newKey: newName)
                onRefreshKey(newName)
            }
        }
        .disabled(keyNameInput == detail.key)
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private var ttlControls: some View {
        Text("TTL:")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: true, vertical: false)
        TextField("-1", text: $ttlInput)
            .textFieldStyle(.roundedBorder)
            .font(.caption.monospaced())
            .frame(width: 64)
        Button("Set TTL") {
            Task {
                let secs = Int64(ttlInput) ?? -1
                try? await dbViewModel.dbManager.redis.setTTL(connection, db: dbIndex, key: detail.key, ttlSeconds: secs)
                onRefreshKey(detail.key)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var deleteKeyButton: some View {
        Button("Delete", role: .destructive) {
            Task {
                try? await dbViewModel.dbManager.redis.deleteKeys(connection, db: dbIndex, keys: [detail.key])
                onDeletedKey()
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var stringEditorToolbar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                Toggle("Formatted Preview (JSON / PHP)", isOn: $showFormattedPreview)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 8)
                copyStringValueButton(compact: false)
                saveStringValueButton(compact: false)
            }

            HStack(spacing: 6) {
                Toggle("Preview", isOn: $showFormattedPreview)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 6)
                copyStringValueButton(compact: true)
                saveStringValueButton(compact: true)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Toggle("Preview", isOn: $showFormattedPreview)
                        .fixedSize(horizontal: true, vertical: false)
                    copyStringValueButton(compact: true)
                    saveStringValueButton(compact: true)
                }
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }

    private func copyStringValueButton(compact: Bool) -> some View {
        Button(compact ? "Copy" : "Copy Value") {
            dbViewModel.appViewModel?.copyToClipboard(stringDraft)
        }
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func saveStringValueButton(compact: Bool) -> some View {
        Button(compact ? "Save" : "Save Value") {
            Task {
                try? await dbViewModel.dbManager.redis.setString(
                    connection,
                    db: dbIndex,
                    key: detail.key,
                    value: stringDraft,
                    ttlSeconds: detail.ttlSeconds > 0 ? detail.ttlSeconds : nil
                )
                onRefreshKey(detail.key)
            }
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func syncDrafts() {
        keyNameInput = detail.key
        ttlInput = String(detail.ttlSeconds)
        stringDraft = detail.stringValue ?? ""
    }
}

private struct AddRedisKeySheet: View {
    @ObservedObject var dbViewModel: HerdyDBViewModel
    let connection: DatabaseConnectionConfig
    let dbIndex: Int
    let onCreated: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var keyName = ""
    @State private var keyType: RedisKeyType = .string
    @State private var fieldOrMember = ""
    @State private var value = ""
    @State private var ttl = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add Redis Key (db\(dbIndex))")
                .font(.headline)

            TextField("Key name (e.g. app:cache:config)", text: $keyName)
                .textFieldStyle(.roundedBorder)

            Picker("Type", selection: $keyType) {
                ForEach([RedisKeyType.string, .hash, .list, .set, .zset]) { t in
                    Text(t.displayName).tag(t)
                }
            }

            if keyType == .hash || keyType == .zset {
                TextField(keyType == .hash ? "Field name" : "Score (number)", text: $fieldOrMember)
                    .textFieldStyle(.roundedBorder)
            }

            Text("Value")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextEditor(text: $value)
                .font(.body.monospaced())
                .frame(height: 110)
                .border(Color.secondary.opacity(0.25))

            TextField("TTL in seconds (optional)", text: $ttl)
                .textFieldStyle(.roundedBorder)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Create Key") {
                    Task {
                        let cleanKey = keyName.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !cleanKey.isEmpty else { return }
                        let ttlVal = Int64(ttl)
                        switch keyType {
                        case .string:
                            try? await dbViewModel.dbManager.redis.setString(connection, db: dbIndex, key: cleanKey, value: value, ttlSeconds: ttlVal)
                        case .hash:
                            try? await dbViewModel.dbManager.redis.setHashField(connection, db: dbIndex, key: cleanKey, field: fieldOrMember, value: value)
                        case .list:
                            try? await dbViewModel.dbManager.redis.listPush(connection, db: dbIndex, key: cleanKey, value: value)
                        case .set:
                            try? await dbViewModel.dbManager.redis.setAdd(connection, db: dbIndex, key: cleanKey, member: value)
                        case .zset:
                            try? await dbViewModel.dbManager.redis.zsetAdd(connection, db: dbIndex, key: cleanKey, score: Double(fieldOrMember) ?? 0, member: value)
                        default:
                            break
                        }
                        if let ttlVal, ttlVal > 0 && keyType != .string {
                            try? await dbViewModel.dbManager.redis.setTTL(connection, db: dbIndex, key: cleanKey, ttlSeconds: ttlVal)
                        }
                        onCreated()
                        dismiss()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(keyName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 440)
    }
}
