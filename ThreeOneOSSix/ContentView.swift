import SwiftUI
import UIKit

struct ContentView: View {
    @State private var selectedTab = 0

    var body: some View {
        TabView(selection: $selectedTab) {
            FeatureView()
                .tabItem { Label("Feature", systemImage: "sparkles") }
                .tag(0)
            AccountView()
                .tabItem { Label("Account", systemImage: "person.crop.circle.fill") }
                .tag(1)
        }
        .tint(ATHTheme.green)
        .preferredColorScheme(.dark)
    }
}

/// Legacy 5013 feature modules remain in the source but are intentionally not
/// exposed from the ATH ELITE product UI.
private struct FeatureView: View {
	    @EnvironmentObject private var licenseManager: LicenseManager
	    @EnvironmentObject private var maintenanceSync: MaintenanceSyncService
	    @State private var selectedMode = "Free Fire"

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 18) {
                    Image("ATHExternalLogo")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 112, height: 112)
                        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 28, style: .continuous)
                                .stroke(ATHTheme.green.opacity(0.7), lineWidth: 1)
                        }
                        .shadow(color: ATHTheme.green.opacity(0.25), radius: 18, y: 8)

                    Text("ATH ELITE")
                        .font(.system(size: 28, weight: .black, design: .rounded))
                        .tracking(2.2)
                        .foregroundStyle(ATHTheme.lightGreen)
	                    Text("FEATURE")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .tracking(2.4)
	                        .foregroundStyle(ATHTheme.muted)

	                    MaintenanceStatusView()

	                    let remoteButtons = maintenanceSync.buttons
	                    HStack(spacing: 12) {
	                        if remoteButtons.isEmpty {
	                            modeButton(title: "Free Fire", icon: "bolt.horizontal.circle")
	                            modeButton(title: "Free Fire Max", icon: "bolt.horizontal.circle.fill")
	                        } else {
	                            ForEach(remoteButtons) { button in
	                                modeButton(title: button.displayName, icon: button.icon ?? "square.grid.2x2")
	                            }
	                        }
	                    }

                    featureCard(
                        icon: "checkmark.shield.fill",
                        title: "Premium access",
                        detail: licenseManager.isActive ? "Active on this device" : "License verification required",
                        color: licenseManager.isActive ? ATHTheme.green : .orange
                    )
                    featureCard(
                        icon: "iphone.gen3",
                        title: "Verified device",
                        detail: AppInfo.displayMachineName,
                        color: ATHTheme.lightGreen
                    )
                    featureCard(
                        icon: "lock.shield.fill",
                        title: "Secure activation",
                        detail: "Access is controlled by the ATH ELITE license service.",
                        color: ATHTheme.green
                    )
                }
                .padding(20)
            }
            .navigationTitle("Feature")
            .scrollContentBackground(.hidden)
            .background(ATHTheme.midnight.ignoresSafeArea())
        }
    }

    private func modeButton(title: String, icon: String) -> some View {
        Button {
            selectedMode = title
        } label: {
            VStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 22, weight: .bold))
                Text(title)
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
            .foregroundStyle(selectedMode == title ? ATHTheme.deepGreen : ATHTheme.lightGreen)
            .frame(maxWidth: .infinity)
            .frame(height: 78)
            .background(
                selectedMode == title
                    ? AnyShapeStyle(LinearGradient(colors: [ATHTheme.lightGreen, ATHTheme.green], startPoint: .topLeading, endPoint: .bottomTrailing))
                    : AnyShapeStyle(ATHTheme.card.opacity(0.94)),
                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(selectedMode == title ? ATHTheme.lightGreen : ATHTheme.green.opacity(0.28), lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
    }

    private func featureCard(icon: String, title: String, detail: String, color: Color) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(color)
                .frame(width: 44, height: 44)
                .background(color.opacity(0.13), in: Circle())
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline.weight(.bold)).foregroundStyle(ATHTheme.lightGreen)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(ATHTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(ATHTheme.card.opacity(0.94), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(ATHTheme.green.opacity(0.24), lineWidth: 1)
        }
    }
}

struct AccountView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var licenseManager: LicenseManager

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label("ATH ELITE", systemImage: "person.crop.circle.fill")
                        .font(.headline)
                    LabeledContent("Status", value: licenseManager.licenseStatus)
                    if let expiry = licenseManager.expirationDate {
                        LabeledContent("Valid until", value: expiry.formatted(date: .abbreviated, time: .shortened))
                        LabeledContent("Time remaining", value: remainingValidity(until: expiry, now: Date()))
                    }
                } header: { Text("Account") }

                Section {
                    if let key = licenseManager.activeLicenseKey {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("License key").font(.subheadline).foregroundStyle(.secondary)
                            Text(key)
                                .font(.system(.body, design: .monospaced))
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, 2)
                    }
                    LabeledContent("Injection", value: licenseManager.injectionAllowed ? "Allowed" : "Disabled")
                } header: { Text("License") }

                Section {
                    HStack {
                        Text("Support status")
                        Spacer()
                        Text(appState.isSupported ? "Verified" : "Unsupported")
                            .foregroundStyle(appState.isSupported ? ATHTheme.green : .red)
                    }
                    LabeledContent("Device", value: AppInfo.displayMachineName)
                    LabeledContent("iOS", value: "\(AppInfo.osVersion) (\(AppInfo.osBuild))")
                    LabeledContent("Backend", value: SandboxAccess.backend.displayName)
                    if let reason = appState.unsupportedMessage {
                        Text(reason)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } header: { Text("Verified Device") }

                Section {
                    Button(role: .destructive) { licenseManager.deactivate() } label: {
                        Text("Remove activation").foregroundStyle(ATHTheme.green)
                    }
                }
            }
            .navigationTitle("Account")
            .tint(ATHTheme.green)
            .scrollContentBackground(.hidden)
            .background(ATHTheme.midnight.ignoresSafeArea())
            .foregroundStyle(ATHTheme.lightGreen)
        }
    }

    private func remainingValidity(until expiry: Date, now: Date) -> String {
        let seconds = expiry.timeIntervalSince(now)
        guard seconds > 0 else { return "Expired" }
        let totalMinutes = Int(seconds / 60)
        let days = totalMinutes / (24 * 60)
        let hours = (totalMinutes % (24 * 60)) / 60
        let minutes = totalMinutes % 60
        if days > 0 { return "\(days) day\(days == 1 ? "" : "s") \(hours) hour\(hours == 1 ? "" : "s") remaining" }
        if hours > 0 { return "\(hours) hour\(hours == 1 ? "" : "s") \(minutes) minute\(minutes == 1 ? "" : "s") remaining" }
        return "\(max(minutes, 1)) minute\(minutes == 1 ? "" : "s") remaining"
    }
}
