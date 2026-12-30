import HerdyCore
import SwiftUI

extension AppViewModel {
  func scanServices(action: ServiceFinding.Action? = nil, item: ServiceFinding? = nil) {
    guard !scanningServices else { return }
    scanningServices = true
    scanError = nil
    let scanner = serviceScanner
    Task {
      defer { scanningServices = false }
      do {
        if let action, let item, let id = item.managedID {
          let valid =
            item.pid.map { serviceStates[id] == .running(pid: $0) }
            ?? (action == .disable && serviceStates[id]?.isRunning != true)
          guard valid, !isMutatingService else {
            scanError = "Service changed. Refresh before continuing."
            return
          }
          if action == .stop { stopManagedService(id) }
          if action == .disable { toggleManagedServiceAutoStart(id, enabled: false) }
        } else if let action, let item {
          try await Task.detached { try scanner.perform(action, on: item) }.value
          if action == .stop { try await Task.sleep(for: .milliseconds(500)) }
        }
        let current = serviceScanner
        serviceFindings = try await Task.detached(priority: .utility) { try current.scan() }.value
        scanDate = Date()
      } catch {
        scanError = error.localizedDescription
      }
    }
  }
}

struct ServiceDiagnosticsView: View {
  @ObservedObject var model: AppViewModel
  @Environment(\.dismiss) private var dismiss
  @State private var query = ""
  @State private var reviewOnly = false
  @State private var pending: ServiceFinding?
  @State private var action: ServiceFinding.Action = .stop

  private func owner(_ item: ServiceFinding) -> String {
    if let path = item.path,
      let site = model.sites.first(where: {
        path == $0.path || path.hasPrefix($0.path + "/")
      })
    {
      return item.owner + " · " + site.name
    }
    return item.owner
  }

  private var filtered: [ServiceFinding] {
    model.serviceFindings.filter { item in
      let fields =
        [item.name, owner(item), item.path ?? "", item.pid.map(String.init) ?? ""] + item.endpoints
      return (!reviewOnly || item.review)
        && (query.isEmpty || fields.joined(separator: " ").localizedCaseInsensitiveContains(query))
    }
  }

  private func message(_ item: ServiceFinding) -> String {
    let target = [item.name, item.pid.map { "PID \($0)" }, item.path].compactMap { $0 }.joined(
      separator: "\n")
    let detail: String
    switch action {
    case .disable: detail = "Prevent automatic startup. Running processes will continue."
    case .stop:
      detail =
        item.name == "postgres" && item.managedID == nil
        ? "Request smart shutdown. PostgreSQL will wait for clients to disconnect. Refresh to check completion."
        : "Connected projects may be interrupted. Data will be kept."
    case .delete: detail = "Move the entire data directory and all its contents to Trash."
    case .remove: detail = "Move the disabled LaunchAgent to Trash. Stored data will be kept."
    }
    return target + "\n\n" + detail
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text("Service Diagnostics & Cleanup").font(.title2.bold())
        Spacer()
        if model.scanningServices { ProgressView().controlSize(.small) }
        Button("Refresh", systemImage: "arrow.clockwise") { model.scanServices() }
          .disabled(model.scanningServices)
      }
      Text(
        "Review temporary services and legacy files before cleanup. External listeners are shown for reference."
      )
      .foregroundStyle(.secondary)
      HStack {
        TextField("Search service, project, port, PID or path", text: $query)
          .textFieldStyle(.roundedBorder)
        Toggle("Needs review (\(model.serviceFindings.filter(\.review).count))", isOn: $reviewOnly)
      }
      if let error = model.scanError { Text(error).foregroundStyle(.red) }
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          ForEach(filtered) { item in
            VStack(alignment: .leading, spacing: 6) {
              HStack {
                if item.review {
                  Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    .accessibilityLabel("Needs review")
                }
                Text(item.name).bold()
                if let pid = item.pid {
                  Text("PID \(String(pid))").monospacedDigit().foregroundStyle(.secondary)
                }
                Spacer()
                ForEach(item.actions, id: \.self) { choice in
                  Button(choice.rawValue) {
                    action = choice
                    pending = item
                  }
                  .buttonStyle(.bordered).controlSize(.small)
                  .disabled(
                    model.scanningServices || model.scanError != nil || model.isMutatingService)
                }
              }
              Text(owner(item)).foregroundStyle(.secondary)
              if !item.endpoints.isEmpty {
                Text(item.endpoints.joined(separator: "   ")).font(.callout.monospaced())
              }
              if let path = item.path, path != "/" {
                HStack {
                  Text(path).font(.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(
                    .middle)
                  Button("Reveal", systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                  }.buttonStyle(.link).controlSize(.small)
                }
              }
            }.padding(.vertical, 10).textSelection(.enabled)
            Divider()
          }
        }.padding(.horizontal, 14)
      }
      .background(.background, in: RoundedRectangle(cornerRadius: 8))
      .overlay {
        if filtered.isEmpty && !model.scanningServices {
          ContentUnavailableView("No matching services", systemImage: "magnifyingglass")
        }
      }
      HStack {
        Text(filtered.count == 1 ? "1 result" : "\(filtered.count) results")
        if let date = model.scanDate {
          Text("· Last scan \(date.formatted(date: .omitted, time: .standard))")
        }
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
      }
    }
    .padding(22).frame(width: 760, height: 560)
    .onAppear { model.scanServices() }
    .alert(
      "\(action.rawValue)?",
      isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
      presenting: pending
    ) { item in
      Button("Cancel", role: .cancel) {}
      Button(action.rawValue, role: .destructive) { model.scanServices(action: action, item: item) }
    } message: { item in
      Text(message(item))
    }
  }
}
