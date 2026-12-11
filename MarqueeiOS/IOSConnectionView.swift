import SwiftUI

/// The sign-in form: server, username and password, then a one-time code
/// when the account uses two-factor authentication.
struct IOSConnectionView: View {
    @ObservedObject var viewModel: ConnectionViewModel
    let submit: (String, String, String) async -> Void
    let submitOTP: (String) async -> Void
    let retryRecovery: () async -> Void
    /// Opens the downloaded videos; nil when there are none.
    var openDownloads: (() -> Void)? = nil

    @State private var serverURL = ""
    @State private var username = ""
    @State private var password = ""
    @State private var otpCode = ""
    @FocusState private var focused: Field?

    private enum Field { case server, username, password, otp }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 10) {
                        BrandMark(size: 72)
                        Text("Marquee").font(.largeTitle.bold())
                        Text("Your AList files and media, in a library.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .listRowBackground(Color.clear)
                }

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

                if let openDownloads {
                    Section {
                        Button(action: openDownloads) {
                            Label("Watch Downloads", systemImage: "arrow.down.circle")
                        }
                    } footer: {
                        Text("Videos downloaded to this device play without a connection.")
                    }
                }
            }
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
            .scrollContentBackground(.hidden)
            .background(AmbientBackground().ignoresSafeArea())
            .disabled(viewModel.state == .submitting)
            .navigationBarTitleDisplayMode(.inline)
        }
        .onAppear(perform: prefill)
        .animation(.easeInOut(duration: 0.2), value: viewModel.state)
    }

    private var signInSection: some View {
        Section {
            TextField("Server", text: $serverURL, prompt: Text("https://alist.example.com"))
                .textContentType(.URL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.next)
                .focused($focused, equals: .server)
                .onSubmit { focused = .username }
            TextField("Username", text: $username)
                .textContentType(.username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.next)
                .focused($focused, equals: .username)
                .onSubmit { focused = .password }
            SecureField("Password", text: $password)
                .textContentType(.password)
                .submitLabel(.go)
                .focused($focused, equals: .password)
                .onSubmit(connect)
        } header: {
            Text("Connect to your server")
        } footer: {
            Button(action: connect) {
                HStack {
                    if viewModel.state == .submitting {
                        ProgressView().tint(.white)
                    }
                    Text("Connect").bold()
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(serverURL.isEmpty || username.isEmpty)
            .padding(.top, 12)
        }
    }

    private var otpSection: some View {
        Section {
            TextField("One-time code", text: $otpCode)
                .textContentType(.oneTimeCode)
                .keyboardType(.numberPad)
                .focused($focused, equals: .otp)
                .onSubmit(verify)
        } header: {
            Text("Two-factor authentication")
        } footer: {
            HStack {
                Button("Cancel") { viewModel.cancelOTP() }
                    .buttonStyle(.bordered)
                Spacer()
                Button("Verify", action: verify)
                    .buttonStyle(.borderedProminent)
                    .disabled(otpCode.isEmpty)
            }
            .controlSize(.large)
            .padding(.top, 12)
        }
        .onAppear { focused = .otp }
    }

    private func prefill() {
        if let saved = viewModel.rememberedConnection {
            serverURL = saved.baseURL.absoluteString
            username = saved.username
        }
    }

    private func connect() {
        guard !serverURL.isEmpty, !username.isEmpty else { return }
        focused = nil
        Task { await submit(serverURL, username, password) }
    }

    private func verify() {
        guard !otpCode.isEmpty else { return }
        focused = nil
        Task { await submitOTP(otpCode) }
    }
}
