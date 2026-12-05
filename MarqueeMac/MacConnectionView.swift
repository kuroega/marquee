import SwiftUI

/// Sign-in form, sized and styled like a Mac welcome window.
struct MacConnectionView: View {
    @ObservedObject var viewModel: ConnectionViewModel
    let submit: (String, String, String) async -> Void
    let submitOTP: (String) async -> Void
    let retryRecovery: () async -> Void

    @State private var serverURL = ""
    @State private var username = ""
    @State private var password = ""
    @State private var otpCode = ""
    @FocusState private var focused: Field?

    private enum Field { case server, username, password, otp }

    var body: some View {
        HStack(spacing: 0) {
            welcome
                .frame(width: 300)
                .frame(maxHeight: .infinity)
                .background(AmbientBackground())

            Form {
                if viewModel.state == .otpRequired {
                    otpSection
                } else {
                    signInSection
                }
                if case let .failed(message) = viewModel.state {
                    Section {
                        Label(message, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                        if viewModel.canRetryRecovery {
                            Button("Try Again") { Task { await retryRecovery() } }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .frame(maxWidth: 520, maxHeight: 380)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .disabled(viewModel.state == .submitting)
        }
        .onAppear(perform: prefill)
        .animation(.easeInOut(duration: 0.2), value: viewModel.state)
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 14) {
            BrandMark(size: 72)
            Text("Marquee")
                .font(.largeTitle.bold())
            Text("Your AList files and media, in a library.")
                .font(.title3)
                .foregroundStyle(.secondary)
        }
        .padding(32)
    }

    private var signInSection: some View {
        Section {
            TextField("Server", text: $serverURL, prompt: Text("https://alist.example.com"))
                .textContentType(.URL)
                .focused($focused, equals: .server)
            TextField("Username", text: $username)
                .textContentType(.username)
                .focused($focused, equals: .username)
            SecureField("Password", text: $password)
                .textContentType(.password)
                .focused($focused, equals: .password)
                .onSubmit(connect)
        } header: {
            Text("Connect to your server")
                .font(.title2.bold())
                .foregroundStyle(.primary)
                .padding(.bottom, 6)
        } footer: {
            HStack {
                if viewModel.state == .submitting {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                Button("Connect", action: connect)
                    .keyboardShortcut(.defaultAction)
                    .disabled(serverURL.isEmpty || username.isEmpty)
            }
            .padding(.top, 8)
        }
    }

    private var otpSection: some View {
        Section {
            TextField("One-time code", text: $otpCode)
                .textContentType(.oneTimeCode)
                .focused($focused, equals: .otp)
                .onSubmit(verify)
        } header: {
            Text("Two-factor authentication")
                .font(.title2.bold())
                .foregroundStyle(.primary)
        } footer: {
            HStack {
                Button("Cancel") { viewModel.cancelOTP() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Verify", action: verify)
                    .keyboardShortcut(.defaultAction)
                    .disabled(otpCode.isEmpty)
            }
            .padding(.top, 8)
        }
        .onAppear { focused = .otp }
    }

    private func prefill() {
        if let saved = viewModel.rememberedConnection {
            serverURL = saved.baseURL.absoluteString
            username = saved.username
            focused = .password
        } else {
            focused = .server
        }
    }

    private func connect() {
        guard !serverURL.isEmpty, !username.isEmpty else { return }
        Task { await submit(serverURL, username, password) }
    }

    private func verify() {
        guard !otpCode.isEmpty else { return }
        Task { await submitOTP(otpCode) }
    }
}
