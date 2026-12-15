import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import HerdyCore
import SwiftUI

struct ExposeView: View {
    @ObservedObject var viewModel: AppViewModel
    @State private var chosenSiteID: String = ""
    @State private var chosenProvider: ExposeProvider = .cloudflareQuick
    @State private var qrSession: ExposeSession? = nil

    private var shareableSites: [DetectedSite] {
        viewModel.sites.filter { !$0.isLocalPilot }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Expose — Site Sharing")
                            .font(.title2.bold())
                        Text("Share any local site securely via Cloudflare Tunnel or Tailscale Serve / Funnel.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        viewModel.refreshDiagnostics()
                    } label: {
                        Label("Refresh Providers", systemImage: "arrow.clockwise")
                    }
                }

                // Provider readiness cards
                HStack(spacing: 12) {
                    GroupBox {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(viewModel.cloudflaredPath != nil ? Color.green : Color.orange)
                                        .frame(width: 8, height: 8)
                                    Text("Cloudflare Tunnel (cloudflared)")
                                        .font(.headline)
                                }
                                Text(viewModel.cloudflaredPath ?? "Not installed — Quick Tunnels require `cloudflared`")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if viewModel.cloudflaredPath == nil {
                                Button {
                                    viewModel.installCloudflared()
                                } label: {
                                    if viewModel.isInstallingCloudflared {
                                        ProgressView().controlSize(.small)
                                    } else {
                                        Text("Install")
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(viewModel.isInstallingCloudflared)
                            }
                        }
                        .padding(6)
                    }

                    GroupBox {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(viewModel.tailscaleStatus.running ? Color.green : Color.orange)
                                        .frame(width: 8, height: 8)
                                    Text("Tailscale (Serve & Funnel)")
                                        .font(.headline)
                                }
                                Text(viewModel.tailscaleStatus.detail)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                        }
                        .padding(6)
                    }
                }

                // Quick Share Bar
                GroupBox("Share a Local Site") {
                    HStack(spacing: 12) {
                        Picker("Site", selection: $chosenSiteID) {
                            ForEach(shareableSites) { site in
                                Text("\(site.name) (\(site.domain))").tag(site.id)
                            }
                        }
                        .frame(maxWidth: 260)

                        Picker("Provider", selection: $chosenProvider) {
                            ForEach(ExposeProvider.allCases) { provider in
                                Text(provider.displayName).tag(provider)
                            }
                        }
                        .frame(maxWidth: 260)

                        Spacer()

                        Button {
                            let targetID = chosenSiteID.isEmpty ? (shareableSites.first?.id ?? "") : chosenSiteID
                            guard !targetID.isEmpty else { return }
                            viewModel.startExpose(siteID: targetID, provider: chosenProvider)
                        } label: {
                            Label("Start Sharing", systemImage: "antenna.radiowaves.left.and.right")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(shareableSites.isEmpty)
                    }
                    .padding(8)
                }

                // Active Tunnels / Shares
                GroupBox("Active Shares (\(viewModel.exposeSessions.count))") {
                    if viewModel.exposeSessions.isEmpty {
                        VStack(spacing: 8) {
                            Text("No active shares.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Text("Start a Cloudflare Quick Tunnel for instant public URLs, or Tailscale Serve for private mobile/team testing.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(16)
                    } else {
                        VStack(spacing: 10) {
                            ForEach(viewModel.exposeSessions) { session in
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 8) {
                                            Text(session.siteDomain)
                                                .font(.headline)
                                            Text(session.provider.shortName)
                                                .font(.caption2.weight(.semibold))
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 2)
                                                .background(Color.accentColor.opacity(0.15))
                                                .foregroundStyle(Color.accentColor)
                                                .clipShape(Capsule())
                                        }

                                        if let url = session.publicURL {
                                            HStack(spacing: 6) {
                                                Image(systemName: "lock.fill")
                                                    .font(.caption)
                                                    .foregroundStyle(.green)
                                                Text(url)
                                                    .font(.callout.monospaced())
                                                    .textSelection(.enabled)
                                            }
                                        } else {
                                            HStack(spacing: 6) {
                                                ProgressView().controlSize(.small)
                                                Text("Provisioning tunnel URL...")
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                    }

                                    Spacer()

                                    if let url = session.publicURL {
                                        Button {
                                            viewModel.copyToClipboard(url)
                                        } label: {
                                            Label("Copy", systemImage: "doc.on.doc")
                                        }
                                        .controlSize(.small)

                                        Button {
                                            if let parsed = URL(string: url) {
                                                NSWorkspace.shared.open(parsed)
                                            }
                                        } label: {
                                            Label("Open", systemImage: "arrow.up.right.square")
                                        }
                                        .controlSize(.small)

                                        Button {
                                            qrSession = session
                                        } label: {
                                            Label("QR", systemImage: "qrcode")
                                        }
                                        .controlSize(.small)
                                    }

                                    Button("Stop") {
                                        viewModel.stopExpose(session.id)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .tint(.red)
                                    .controlSize(.small)
                                }
                                .padding(8)
                                .background(Color.secondary.opacity(0.06))
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                            }
                        }
                        .padding(6)
                    }
                }
            }
            .padding(20)
        }
        .onAppear {
            if !shareableSites.contains(where: { $0.id == chosenSiteID }) {
                chosenSiteID = shareableSites.first(where: { $0.id == viewModel.selectedSiteID })?.id
                    ?? shareableSites.first?.id ?? ""
            }
        }
        .sheet(item: $qrSession) { session in
            QRCodeSheet(session: session)
        }
    }
}

private struct QRCodeSheet: View {
    let session: ExposeSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 14) {
            Text("Scan to Open on Mobile")
                .font(.headline)
            Text(session.siteDomain)
                .font(.caption)
                .foregroundStyle(.secondary)

            if let url = session.publicURL, let image = renderQRCode(from: url) {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 210, height: 210)
                    .padding(10)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }

            if let url = session.publicURL {
                Text(url)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }

            Button("Close") {
                dismiss()
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(22)
        .frame(width: 320)
    }

    private func renderQRCode(from string: String) -> NSImage? {
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: scaled.extent.width, height: scaled.extent.height))
    }
}
