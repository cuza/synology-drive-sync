import SwiftUI

struct SignInView: View {
    @ObservedObject var account: AccountController
    @Environment(\.dismiss) private var dismiss
    @State private var server = ""
    @State private var username = ""
    @State private var password = ""
    @State private var otp = ""
    /// The code step stays up while a code is being checked.
    @State private var onCodeStep = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 48, height: 48)
                VStack(alignment: .leading) {
                    Text("Synology Drive").font(.headline)
                    Text(onCodeStep ? "Enter the one-time code for \(username)." : "Sign in to your NAS.")
                        .foregroundStyle(.secondary)
                }
            }
            if onCodeStep { codeStep } else { credentialsStep }
        }
        .padding(20)
        .frame(width: 420)
        .onChange(of: account.state) { _, state in
            switch state {
            case .signedIn: dismiss()
            case .needsOTP: onCodeStep = true
            case .failed, .signedOut, .confirmCertificate: onCodeStep = false
            default: break
            }
        }
    }

    private var busy: Bool { account.state == .signingIn }

    private var credentialsStep: some View {
        Form {
            TextField("Server", text: $server, prompt: Text("nas.example.com:5001"))
            TextField("User name", text: $username)
            SecureField("Password", text: $password)
            statusView
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Continue") {
                    otp = ""
                    Task { await account.signIn(server: server, username: username, password: password, otp: nil) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(server.isEmpty || username.isEmpty || password.isEmpty || busy)
            }
        }
    }

    private var codeStep: some View {
        Form {
            TextField("One-time code", text: $otp, prompt: Text("6 digits"))
                .textContentType(.oneTimeCode)
            if account.otpRejected {
                Text("That code was not accepted. Wait for a new one and try again.").foregroundStyle(.red)
            }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Back") {
                    onCodeStep = false
                    account.cancelSignIn()
                }
                Button("Sign In") { Task { await account.submitOTP(otp) } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(otp.isEmpty || busy)
            }
        }
    }

    @ViewBuilder private var statusView: some View {
        switch account.state {
        case .confirmCertificate(let sha256):
            VStack(alignment: .leading, spacing: 6) {
                Text("This server's certificate is not trusted by macOS. Check that the SHA-256 fingerprint matches the one shown in DSM under Control Panel, Security, Certificate.")
                Text(sha256.map { String(format: "%02X", $0) }.joined(separator: ":"))
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                Button("Trust This Certificate") {
                    Task { await account.trustCertificateAndRetry() }
                }
            }
        case .failed(let message):
            Text(message).foregroundStyle(.red)
        default:
            EmptyView()
        }
    }
}
