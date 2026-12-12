import SwiftUI

struct AccountDialogButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        let secondary = configuration.role == .cancel
        configuration.label
            .frame(maxWidth: .infinity, minHeight: 48)
            .foregroundStyle(secondary ? Color.black : Color.white)
            .background(secondary ? Color(white: 0.92) : Color(red: 0.02, green: 0.35, blue: 0.76), in: Capsule())
            .brightness(configuration.isPressed ? -0.08 : 0)
    }
}

struct PanelCloseButton: View {
    let close: () -> Void

    var body: some View {
        Button(action: close) {
            Image(systemName: "xmark").font(.subheadline.bold())
                .frame(width: 30, height: 30).background(.quaternary, in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .foregroundStyle(.secondary)
        .accessibilityLabel("Close")
    }
}

struct AccountPanelHeader: View {
    let title: LocalizedStringKey
    var closeDisabled = false
    let close: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(title).font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            PanelCloseButton(close: close)
                .disabled(closeDisabled)
        }
    }
}

private struct AccountPanelHeight: CustomPresentationDetent {
    static func height(in context: Context) -> CGFloat? {
        context.dynamicTypeSize.isAccessibilitySize ? context.maxDetentValue : min(260, context.maxDetentValue)
    }
}

struct AccountPanel<Content: View>: View {
    var expanded = false
    var compactDetent = PresentationDetent.custom(AccountPanelHeight.self)
    var closeDisabled = false
    let close: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            AccountPanelHeader(title: "Libo/Libo Account", closeDisabled: closeDisabled, close: close)
            content()
        }
        .padding(.horizontal, 24)
        .padding(.top, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .presentationDetents(expanded ? [.large] : [compactDetent])
        .presentationDragIndicator(.visible)
    }
}

private enum ProfilePanelHeight: CustomPresentationDetent {
    static func height(in context: Context) -> CGFloat? {
        context.dynamicTypeSize.isAccessibilitySize ? context.maxDetentValue : min(450, context.maxDetentValue)
    }
}

private struct MembershipCard: View {
    let membership: StudioMembership?
    let loading: Bool
    @Environment(\.locale) private var locale

    private var status: Text {
        switch membership {
        case .inactive: Text("Subscription inactive")
        case .permanent: Text("Always active")
        case .active(let date?, _):
            Text("Active until \(date.formatted(.dateTime.day().month(.wide).year().locale(locale)))")
        case .active: Text("Subscription active")
        case nil: loading ? Text("Checking subscription…") : Text("Subscription status unavailable")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: "ЛИБО/ЛИБО+")
                    .font(.headline.weight(.black))
                    .foregroundStyle(.yellow)
                status.font(.headline)
            }
            .accessibilityElement(children: .combine)
            if let membership, let url = membership.telegramURL {
                let title: LocalizedStringKey = membership == .inactive ? "Get a subscription" : "Manage subscription"
                Link(destination: url) {
                    Label(title, systemImage: "paperplane")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(.white, in: Capsule())
                        .foregroundStyle(.black)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens Telegram")
                Text("Opens Telegram").font(.footnote)
                    .foregroundStyle(.white.opacity(0.75))
                    .frame(maxWidth: .infinity)
                    .accessibilityHidden(true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(.white)
        .background(Color(white: 0.14), in: RoundedRectangle(cornerRadius: 16))
    }
}

struct AccountProfileScreen: View {
    let signIn: () -> Void
    @Environment(PodcastLibrary.self) private var library
    @Environment(CloudCoordinator.self) private var cloud
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingSignOut = false
    @State private var errorMessage: String?

    var body: some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            ZStack {
                Color.black.opacity(0.45).ignoresSafeArea()
                    .onTapGesture { dismiss() }
                    .accessibilityHidden(true)
                profilePanel
                    .frame(maxWidth: 500, maxHeight: 580)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 24))
                    .padding(16)
                    .accessibilityAction(.escape) { dismiss() }
            }
            .presentationBackground(.clear)
        } else {
            profilePanel
        }
    }

    private var profilePanel: some View {
        AccountPanel(compactDetent: .custom(ProfilePanelHeight.self), close: { dismiss() }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 14) {
                        ZStack {
                            Circle().fill(.purple.opacity(0.12))
                            if let initials = library.profile?.initials { Text(verbatim: initials).font(.headline) }
                            else { Image(systemName: "person.fill") }
                        }
                        .foregroundStyle(.purple)
                        .frame(width: 54, height: 54)
                        .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(library.profile?.name ?? AppLocalization.string("Profile")).font(.headline)
                            if let username = library.profile?.username {
                                Text(verbatim: "@" + username).foregroundStyle(.secondary)
                            }
                        }
                    }
                    MembershipCard(membership: library.needsReauthentication ? nil : library.profile?.membership,
                                   loading: library.busy && !library.needsReauthentication)
                    Label(cloud.status, systemImage: "icloud").font(.footnote).foregroundStyle(.secondary)
                    if library.needsReauthentication {
                        Button("Sign in with Telegram", action: signIn)
                    }
                    Divider()
                    if library.hasGuestData {
                        Button("Add Guest Library") { Task { await library.importGuestLibrary() } }
                            .disabled(library.importingGuest)
                    }
                    Button(role: .destructive) { confirmingSignOut = true } label: {
                        Label("Sign Out", systemImage: "rectangle.portrait.and.arrow.right")
                            .font(.headline)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .tint(.red)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .alert("Sign out?", isPresented: $confirmingSignOut) {
            Button("Cancel", role: .cancel) {}
            Button("Sign Out", role: .destructive) {
                do {
                    try library.signOut()
                    dismiss()
                    Task { await library.refresh(quietIfCached: true) }
                } catch { errorMessage = LibraryError.message(for: error) }
            }
        } message: { Text(library.signOutMessage) }
        .alert("Libo/Libo", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("Close", role: .cancel) {}
        } message: { Text(errorMessage ?? "") }
    }
}
