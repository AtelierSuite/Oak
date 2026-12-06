import SwiftUI
#if os(macOS)
import AppKit
#endif

/// The native secure form for `request_secret` (#11). The value goes straight to `SecretVault`.
struct SecretSheet: View {
    let request: SecretVault.Request
    let submit: (String?) -> Void
    @State private var value = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(title, systemImage: "lock.fill")
                .font(.title3.bold())
            HStack(spacing: 6) {
                Image(systemName: "globe")
                Text(request.host).fontWeight(.semibold)
            }
            .font(.headline)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Website \(request.host)")
            if let taskHost = request.taskHost {
                Label("This is a different site from where the task started (\(taskHost)). Only continue if you trust \(request.host).",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("hostWarning")
            }
            Text(request.label)
                .foregroundStyle(.secondary)
            SecureField(placeholder, text: $value)
                .focused($focused)
                .textFieldStyle(.roundedBorder)
                .onSubmit(send)
                .accessibilityIdentifier("secretField")
                #if os(iOS)
                .textContentType(contentType)
                .keyboardType(request.kind == .otp || request.kind == .pin ? .numberPad : .default)
                #else
                .textContentType(request.kind == .otp ? .oneTimeCode : .password)
                #endif
            Text("Oak fills this in for you. The AI model never sees it.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            HStack {
                Button(role: .cancel) { submit(nil) }
                    .accessibilityIdentifier("secretCancel")
                Spacer()
                Button("Fill In", action: send)
                    .buttonStyle(.borderedProminent)
                    .disabled(value.isEmpty)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("secretFill")
            }
        }
        .padding(24)
        .frame(minWidth: 360)
        .onAppear { focused = true }
        .presentationDetents([.medium])
        .interactiveDismissDisabled()
        #if os(macOS)
        .background(HideFromScreenCapture())
        #endif
    }

    private func send() {
        guard !value.isEmpty else { return }
        let v = value
        value = ""
        submit(v)
    }

    private var title: LocalizedStringKey {
        switch request.kind {
        case .password: "Enter your password"
        case .otp: "Enter the code"
        case .pin: "Enter your PIN"
        case .other: "Enter the secret"
        }
    }

    private var placeholder: LocalizedStringKey {
        switch request.kind {
        case .password: "Password"
        case .otp: "One-time code"
        case .pin: "PIN"
        case .other: "Secret"
        }
    }

    #if os(iOS)
    private var contentType: UITextContentType {
        switch request.kind {
        case .otp: .oneTimeCode
        default: .password
        }
    }
    #endif
}

#if os(macOS)
/// Marks the sheet's window as excluded from screenshots and screen sharing.
private struct HideFromScreenCapture: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { v.window?.sharingType = .none }
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        nsView.window?.sharingType = .none
    }
}
#endif
