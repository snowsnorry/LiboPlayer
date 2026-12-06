import SwiftUI

struct WatchAccount: View {
    @Environment(PodcastLibrary.self) private var library
    @Environment(CloudCoordinator.self) private var cloud
    @State private var confirmingSignOut = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 7) {
                if library.isSignedIn {
                    profileRow
                    WatchMembershipCard(membership: library.needsReauthentication ? nil : library.profile?.membership,
                                        loading: library.busy && !library.needsReauthentication)
                } else {
                    Text("Sign in on iPhone or iPad to connect through iCloud.")
                }
                Label(cloud.status, systemImage: "icloud")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if library.isSignedIn {
                    if library.hasGuestData {
                        Button("Add Guest Library") { Task { await library.importGuestLibrary() } }
                            .disabled(library.importingGuest)
                    }
                    Button("Sign Out", role: .destructive) { confirmingSignOut = true }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
        }
        .navigationTitle("Account")
        .alert("Sign out?", isPresented: $confirmingSignOut) {
            Button("Cancel", role: .cancel) {}
            Button("Sign Out", role: .destructive) {
                do { try library.signOut() } catch { library.message = LibraryError.message(for: error) }
            }
        } message: { Text(library.signOutMessage) }
    }

    private var profileRow: some View {
        HStack(spacing: 6) {
            ZStack {
                Circle().fill(.purple.opacity(0.18))
                if let initials = library.profile?.initials { Text(verbatim: initials) }
                else { Image(systemName: "person.fill") }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.purple)
            .frame(width: 28, height: 28)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(library.profile?.name ?? AppLocalization.string("Connected"))
                    .font(.subheadline.weight(.semibold))
                if let username = library.profile?.username {
                    Text(verbatim: "@" + username).font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct WatchMembershipCard: View {
    let membership: StudioMembership?
    let loading: Bool
    @Environment(\.locale) private var locale
    @ScaledMetric(relativeTo: .headline) private var wordmarkSize = 15.0

    private var status: Text {
        switch membership {
        case .inactive: Text("Inactive")
        case .permanent: Text("Always active")
        case .active(let date?, _):
            Text("Active until \(date.formatted(.dateTime.day().month(.wide).year().locale(locale)))")
        case .active: Text("Active")
        case nil: loading ? Text("Checking subscription…") : Text("Subscription status unavailable")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 0) {
                Text(verbatim: "ЛИБО/ЛИБО").font(.system(size: wordmarkSize, weight: .black))
                Text(verbatim: "+")
                    .font(.system(size: wordmarkSize * 0.6, weight: .black))
                    .offset(y: -wordmarkSize * 0.2)
            }
            .foregroundStyle(.yellow)
            .accessibilityLabel(Text(verbatim: "Либо/Либо+"))
            status.font(.subheadline.weight(.regular))
                .foregroundStyle(Color(white: 0.74))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(white: 0.14), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }
}
