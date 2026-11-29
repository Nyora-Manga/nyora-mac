import SwiftUI

@MainActor
struct WelcomeView: View {
    @EnvironmentObject var appState: AppState
    @StateObject private var backupSession = NyoraBackupRestoreSession()
    @State private var isBackupPreviewPresented = false
    @State private var isBackupFileOperationInProgress = false
    @State private var appearing = false
    @State private var showConflictDialog = false
    @State private var email = ""
    @State private var password = ""
    @State private var isCreatingAccount = false

    var body: some View {
        ZStack {
            // MARK: - Animated Aurora Background
            AuroraBackground()
                .ignoresSafeArea()

            // MARK: - Content Card
            VStack(spacing: 40) {
                // Header
                welcomeHeader

                // Buttons
                welcomeActions
            }
            .padding(60)
            .background {
                RoundedRectangle(cornerRadius: 40, style: .continuous)
                    .fill(.regularMaterial)
                    .shadow(color: .black.opacity(0.25), radius: 50, y: 25)
                    .overlay {
                        RoundedRectangle(cornerRadius: 40, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [.white.opacity(0.3), .clear, .white.opacity(0.1)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 1.5
                            )
                    }
            }
            .frame(maxWidth: 600)
        }
        .sheet(isPresented: $isBackupPreviewPresented, onDismiss: {
            if backupSession.result != nil { finish() }
        }) {
            BackupRestorePreviewView(session: backupSession, isPresented: $isBackupPreviewPresented)
                .environmentObject(appState)
        }
        .onAppear {
            withAnimation(.spring(response: 0.8, dampingFraction: 0.75).delay(0.2)) {
                appearing = true
            }
        }
        .confirmationDialog(
            "Local Data Detected",
            isPresented: $showConflictDialog,
            titleVisibility: .visible
        ) {
            Button("Merge Local & Cloud") {
                confirmSignIn(mode: .merge)
            }
            Button("Replace Local with Cloud", role: .destructive) {
                confirmSignIn(mode: .replace)
            }
            Button("Cancel", role: .cancel) {
                Task { await appState.supabaseSignOut() }
            }
        } message: {
            Text("You already have library data on this device. Would you like to merge it with your cloud library, or replace this local data with what's in the cloud?")
        }
    }

    private var welcomeActions: some View {
        VStack(spacing: 18) {
            let isBusy = appState.isSupabaseSigningIn || appState.isSupabaseSyncing || isBackupFileOperationInProgress || backupSession.isWorking

            authenticationControls

            // Backup Restore
            Button {
                if !isBusy {
                    Task {
                        await importBackup()
                    }
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.down.doc.fill")
                    Text("Restore from Backup")
                }
                .font(.headline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(.ultraThinMaterial)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(.white.opacity(0.1), lineWidth: 1)
                }
            }
            .buttonStyle(.plain)
            .opacity(isBusy ? 0.5 : 1.0)
            .scaleEffect(appearing ? 1 : 0.9)

            // Guest Mode
            Button {
                if !isBusy { finish() }
            } label: {
                Text("Continue as Guest")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
                    .padding(.horizontal, 16)
                    .background(Capsule().fill(.quaternary.opacity(0.5)))
            }
            .buttonStyle(.plain)
            .opacity(isBusy ? 0.5 : 1.0)
            .padding(.top, 4)
            .opacity(appearing ? 1 : 0)

            if let status = appState.statusMessage {
                HStack(spacing: 8) {
                    if appState.isSupabaseSyncing {
                        ProgressView().controlSize(.small)
                    }
                    Text(status)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 12)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: 340)
    }

    private var welcomeHeader: some View {
        VStack(spacing: 20) {
            ZStack {
                Circle()
                    .fill(Color.appAccent.opacity(0.2))
                    .frame(width: 120, height: 120)
                    .blur(radius: 24)

                Image(bundleResource: "NyoraLogo")
                    .resizable()
                    .frame(width: 92, height: 92)
                    .clipShape(Circle())
                    .shadow(color: Color.appAccent.opacity(0.4), radius: 16, y: 8)
            }
            .scaleEffect(appearing ? 1 : 0.7)
            .opacity(appearing ? 1 : 0)

            VStack(spacing: 12) {
                Text("破壊 · Manga, anywhere the night takes you")
                    .font(.system(size: 12, weight: .semibold))
                    .tracking(2)
                    .foregroundStyle(Color.appAccent)

                Text("Read like the world can wait.")
                    .font(.system(size: 36, weight: .black, design: .rounded))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(
                        LinearGradient(
                            colors: [.primary, .primary.opacity(0.8)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                Text("Nyora pulls hundreds of sources into one quiet shelf and remembers exactly where you stopped — on your phone, your tablet, your desk. Sign in to sync and back it up, or just start reading.")
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: 400)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .offset(y: appearing ? 0 : 24)
            .opacity(appearing ? 1 : 0)
        }
    }

    private var authenticationControls: some View {
        let isBusy = appState.isSupabaseSigningIn || appState.isSupabaseSyncing || isBackupFileOperationInProgress || backupSession.isWorking
        return VStack(spacing: 18) {
        VStack(spacing: 12) {
            TextField("Email", text: $email)
                .textFieldStyle(.roundedBorder)
                .textContentType(.emailAddress)
                .disabled(isBusy)

            SecureField("Password", text: $password)
                .textFieldStyle(.roundedBorder)
                .textContentType(isCreatingAccount ? .newPassword : .password)
                .disabled(isBusy)
                .onSubmit { if !isBusy { authenticate() } }
        }

        Button {
            if !isBusy { authenticate() }
        } label: {
            HStack(spacing: 12) {
                if appState.isSupabaseSigningIn {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: isCreatingAccount ? "person.badge.plus" : "person.crop.circle.badge.checkmark")
                }
                Text(isCreatingAccount ? "Create Nyora Account" : "Sign In to Nyora Sync")
                    .font(.headline.weight(.bold))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(Color.white)
            .foregroundStyle(Color(white: 0.13))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: 10, y: 5)
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(.black.opacity(0.08), lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .opacity(isBusy ? 0.5 : 1.0)
        .scaleEffect(appearing ? 1 : 0.9)
        .keyboardShortcut("s", modifiers: [.command])

        Button(isCreatingAccount ? "Already have an account? Sign in" : "New to Nyora? Create an account") {
            isCreatingAccount.toggle()
            appState.statusMessage = nil
        }
        .buttonStyle(.plain)
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(Color.appAccent)
        .disabled(isBusy)

        }
    }

    @MainActor
    private func importBackup() async {
        guard !isBackupFileOperationInProgress && !backupSession.isWorking else {
            appState.statusMessage = "Another backup operation is already in progress"
            return
        }
        isBackupFileOperationInProgress = true
        defer { isBackupFileOperationInProgress = false }
        guard let contentType = NyoraBackupFileContract.contentType else {
            appState.statusMessage = "Restore failed: Nyora backup file type is unavailable"
            return
        }
        let panel = NSOpenPanel()
        panel.title = "Restore Nyora backup"
        panel.allowedContentTypes = [contentType]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try await Task.detached(priority: .userInitiated) {
                try Data(contentsOf: url)
            }.value
            await backupSession.preview(data) { archive, mode in
                try await appState.helper.backupPlan(archive, mode: mode)
            }
            if backupSession.plan != nil {
                isBackupPreviewPresented = true
            } else {
                appState.statusMessage = "Restore validation failed: \(backupSession.errorMessage ?? "Unknown error")"
            }
        } catch {
            appState.statusMessage = "Restore validation failed: \(error.localizedDescription)"
        }
    }

    private enum SignInMode { case merge, replace }

    private func authenticate() {
        guard !appState.isSupabaseSigningIn else { return }
        let normalizedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalizedEmail.contains("@"), !password.isEmpty else {
            appState.statusMessage = "Enter a valid email address and password."
            return
        }
        if isCreatingAccount && password.count < 6 {
            appState.statusMessage = "Use a password with at least 6 characters."
            return
        }
        Task {
            let ok = if isCreatingAccount {
                await appState.supabaseRegister(email: normalizedEmail, password: password)
            } else {
                await appState.supabaseSignIn(email: normalizedEmail, password: password)
            }
            if ok {
                if await appState.supabaseHasLocalData() {
                    self.showConflictDialog = true
                } else {
                    if await appState.supabaseRestoreFromCloud() { finish() }
                }
            }
        }
    }

    private func confirmSignIn(mode: SignInMode) {
        Task {
            let succeeded = if mode == .replace {
                await appState.supabaseRestoreFromCloud()
            } else {
                await appState.supabaseSync()
            }
            if succeeded { finish() }
        }
    }

    private func finish() {
        withAnimation {
            appState.readerPrefs.isOnboardingComplete = true
        }
    }
}

// MARK: - Aurora Background Helper

@MainActor
private struct AuroraBackground: View {
    @State private var animate = false

    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)

            // Large blurred blobs
            Circle()
                .fill(Color.appAccent.opacity(0.15))
                .frame(width: 600, height: 600)
                .blur(radius: 100)
                .offset(x: animate ? 200 : -200, y: animate ? -100 : 100)

            Circle()
                .fill(Color.purple.opacity(0.1))
                .frame(width: 500, height: 500)
                .blur(radius: 120)
                .offset(x: animate ? -200 : 200, y: animate ? 100 : -100)
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 10).repeatForever(autoreverses: true)) {
                animate = true
            }
        }
    }
}
