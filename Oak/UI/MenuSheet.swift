import SwiftUI

/// The sheets opened from the tab overview.
enum MenuSheet: String, Identifiable {
    case skills, settings
    var id: String { rawValue }
}

/// Skills or Settings, presented at the large detent only.
struct MenuSheetContent: View {
    @Environment(\.dismiss) private var dismiss
    let sheet: MenuSheet

    var body: some View {
        NavigationStack {
            Group {
                switch sheet {
                case .skills: SkillsSheet()
                case .settings: SettingsView()
                }
            }
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) { dismiss() }
                        .accessibilityIdentifier("menuDone")
                }
            }
        }
        #if os(iOS)
        .presentationDetents([.large])
        #else
        .frame(minWidth: 480, minHeight: 520)
        #endif
    }
}
