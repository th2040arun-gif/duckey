import SwiftUI

/// Compact "update available" card, shown in the sidebar and the menu bar panel
/// only while there's something to say.
struct UpdateBanner: View {
    @ObservedObject var updater = Updater.shared

    var body: some View {
        switch updater.state {
        case .available(let release):
            card(icon: "arrow.down.circle.fill",
                 title: "Duckey \(release.version) is available",
                 detail: "You have \(Updater.currentVersion).") {
                HStack(spacing: 6) {
                    Button("Install") { updater.install(release) }
                        .buttonStyle(AppButtonStyle(color: .teal, size: 11))
                    Button("What's New") { NSWorkspace.shared.open(release.pageURL) }
                        .buttonStyle(AppButtonStyle(color: .grey, size: 11))
                }
            }
        case .downloading(let progress):
            card(icon: "arrow.down.circle", title: "Downloading update…", detail: nil) {
                ProgressView(value: progress).tint(Saku.teal)
            }
        case .verifying:
            card(icon: "checkmark.shield", title: "Checking the update…",
                 detail: "Verifying its checksum and signature.") { EmptyView() }
        case .installing:
            card(icon: "arrow.triangle.2.circlepath", title: "Installing…",
                 detail: "Duckey will reopen in a moment.") { EmptyView() }
        case .installFailed(let message):
            // Check failures stay in Settings; installation problems show here.
            card(icon: "exclamationmark.triangle.fill", title: "Update not installed", detail: message) {
                Button("Try Again") { updater.check() }
                    .buttonStyle(AppButtonStyle(color: .grey, size: 11))
            }
        default:
            EmptyView()
        }
    }

    private func card<Actions: View>(icon: String, title: String, detail: String?,
                                     @ViewBuilder actions: () -> Actions) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: icon).foregroundStyle(Saku.teal).font(.system(size: 15, weight: .semibold))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                    if let detail {
                        Text(detail).font(.system(size: 11)).foregroundStyle(Saku.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            actions()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Saku.panelHigh))
    }
}

/// The "Updates" section in Settings.
struct UpdateSettings: View {
    @ObservedObject var updater = Updater.shared
    @AppStorage(Pref.autoUpdateCheck) private var autoCheck = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingRow(icon: "arrow.triangle.2.circlepath", title: "Check automatically",
                       detail: "Looks for new releases on GitHub daily.") {
                Toggle("", isOn: $autoCheck)
            }
            SettingRow(icon: "info.circle", title: "Version \(Updater.currentVersion)", detail: statusText) {
                Button(isBusy ? "Checking…" : "Check Now") { updater.check() }
                    .buttonStyle(AppButtonStyle(color: .grey, size: 12))
                    .disabled(isBusy)
            }
            UpdateBanner()
        }
        .onChange(of: autoCheck) { $0 ? updater.startAutomaticChecks() : updater.stopAutomaticChecks() }
    }

    private var isBusy: Bool {
        switch updater.state {
        case .checking, .downloading, .verifying, .installing: true
        default: false
        }
    }

    private var statusText: String {
        switch updater.state {
        case .checking: return "Checking GitHub…"
        case .upToDate: return "You're up to date."
        case .available(let r): return "Version \(r.version) is available."
        case .failed(let m), .installFailed(let m): return m
        default:
            guard let last = updater.lastChecked else { return "Not checked yet." }
            return "Last checked \(last.formatted(.relative(presentation: .named)))."
        }
    }
}
