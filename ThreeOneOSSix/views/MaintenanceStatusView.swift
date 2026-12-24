import SwiftUI

struct MaintenanceStatusView: View {
    @EnvironmentObject private var sync: MaintenanceSyncService

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: sync.maintenance.enabled ? "wrench.and.screwdriver.fill" : "checkmark.circle.fill")
                .foregroundStyle(sync.maintenance.enabled ? .orange : ATHTheme.green)
                .frame(width: 34, height: 34)
                .background((sync.maintenance.enabled ? Color.orange : ATHTheme.green).opacity(0.13), in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(sync.maintenance.enabled ? "Maintenance mode" : "Online")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(ATHTheme.lightGreen)
                Text(sync.maintenanceSummary)
                    .font(.caption)
                    .foregroundStyle(ATHTheme.muted)
                    .lineLimit(2)
            }
            Spacer()
            if sync.isSyncing { ProgressView().controlSize(.small) }
        }
        .padding(14)
        .background(ATHTheme.card.opacity(0.94), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(ATHTheme.green.opacity(0.24), lineWidth: 1) }
    }
}
