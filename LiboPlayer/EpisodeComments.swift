import SwiftUI
import UIKit

struct EpisodeComments: View {
    @Environment(PodcastLibrary.self) private var library
    @Environment(PodcastPlayer.self) private var player
    let episodeID: String
    let scroll: ScrollViewProxy
    @Binding var returningAfterLogin: Bool
    let signIn: () -> Void

    @State private var comments = [EpisodeComment]()
    @State private var loading = true
    @State private var loadFailed = false
    @State private var reload = 0
    @State private var draft = ""
    @State private var isPublic = false
    @State private var sending = false
    @State private var failure: String?
    @State private var confirmation: String?
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct LoadKey: Equatable {
        let session: ObjectIdentifier
        let reload: Int
    }

    private enum Anchor { case composer }

    private var hasText: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var canWrite: Bool {
        library.isSignedIn && library.account != nil && !library.needsReauthentication
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 6) {
                Text("Comments")
                if !comments.isEmpty {
                    Text(comments.count, format: .number).foregroundStyle(.secondary).fontWeight(.regular)
                }
            }
            .font(.title2.bold())
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            ForEach(comments) { comment in
                if comment.id != comments.first?.id { Divider() }
                CommentRow(comment: comment)
            }
            if loading && comments.isEmpty {
                ProgressView("Loading comments…").font(.subheadline)
            } else if loadFailed {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Couldn’t load comments.")
                    Button("Retry") { reload += 1 }
                        .fontWeight(.semibold)
                        .frame(minHeight: 44)
                        .disabled(loading)
                }
            } else if comments.isEmpty {
                Text("No comments yet").foregroundStyle(.secondary)
            }

            if canWrite {
                composer
                    .padding(.bottom, focused ? 12 : 0)
                    .id(Anchor.composer)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { _ in
                        if focused { scroll.scrollTo(Anchor.composer, anchor: .bottom) }
                    }
            } else {
                if !comments.isEmpty { Divider() }
                loginPrompt
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: LoadKey(session: ObjectIdentifier(library.session), reload: reload)) {
            await loadComments()
        }
        .onChange(of: comments.last?.id) {
            if focused { scroll.scrollTo(Anchor.composer, anchor: .bottom) }
        }
        .onChange(of: returningAfterLogin && canWrite && !loading) { _, ready in
            if ready {
                returningAfterLogin = false
                scroll.scrollTo(Anchor.composer, anchor: .bottom)
            }
        }
        .onChange(of: confirmation) { _, value in
            if let value { UIAccessibility.post(notification: .announcement, argument: value) }
        }
        .onChange(of: failure) { _, value in
            if let value { UIAccessibility.post(notification: .announcement, argument: value) }
        }
    }

    private var loginPrompt: some View {
        Button(action: signIn) {
            VStack(alignment: .leading, spacing: 2) {
                if library.needsReauthentication && hasText {
                    Text("To return to your draft,")
                    Text("sign in again with Telegram").fontWeight(.semibold).foregroundStyle(.tint)
                } else {
                    Text("To leave a comment,")
                    Text("sign in with Telegram").fontWeight(.semibold).foregroundStyle(.tint)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let confirmation {
                Label {
                    Text(verbatim: confirmation)
                } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
            }
            TextField("Write a comment…", text: $draft, axis: .vertical)
                .lineLimit(1...6)
                .textFieldStyle(.plain)
                .focused($focused)
                .padding(12)
                .frame(minHeight: 48)
                .background(Color(uiColor: .tertiarySystemFill), in: .rect(cornerRadius: 12))
                .onChange(of: draft) {
                    failure = nil
                    if !hasText { isPublic = false }
                    else { confirmation = nil }
                }
            if let failure {
                Text(failure).font(.subheadline).foregroundStyle(.red)
            }
            if hasText {
                ViewThatFits(in: .horizontal) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            visibility.fixedSize()
                            Spacer(minLength: 12)
                            submit.fixedSize()
                        }
                        visibilityExplanation
                            .frame(idealWidth: 0)
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            visibility
                            visibilityExplanation
                        }
                        submit
                    }
                }
                .transition(.opacity)
            }
        }
        .disabled(sending)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: hasText)
    }

    private var visibility: some View {
        HStack(spacing: 8) {
            Toggle("Public", isOn: $isPublic).labelsHidden().fixedSize()
            Text("Public").accessibilityHidden(true)
        }
    }

    private var visibilityExplanation: some View {
        Group {
            if isPublic {
                Text("Other listeners will see your comment once it’s published.")
            } else {
                Text("Your comment won’t appear in the public discussion.")
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var submit: some View {
        Button(action: send) {
            Group {
                if sending {
                    HStack {
                        ProgressView().tint(.white)
                        Text("Sending…")
                    }
                } else {
                    Text("Send")
                }
            }
            .font(.headline)
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .frame(minHeight: 48)
            .background(Color.accentColor.opacity(sending ? 0.6 : 1), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func loadComments() async {
        loading = true
        loadFailed = false
        let source = library.session
        do {
            // Establishing a new session restarts this task with its new identity.
            guard try await library.sessionForRequest() === source else { return }
            try Task.checkCancellation()
            let result = try await source.comments(for: episodeID)
            guard !Task.isCancelled, source === library.session else { return }
            comments = result
        } catch {
            guard !Task.isCancelled, source === library.session else { return }
            if case LibraryError.expired = error { library.reportExpiredSession(source) }
            loadFailed = true
        }
        loading = false
    }

    private func send() {
        guard !sending, hasText, canWrite, let owner = library.account else { return }
        let position = player.current?.id == episodeID ? player.position : nil
        let text = draft
        let publish = isPublic
        sending = true
        focused = false
        failure = nil
        Task {
            defer { sending = false }
            do {
                let source = try await library.sessionForRequest()
                guard owner == library.account, source === library.session, canWrite else { return }
                let message: String
                do {
                    message = try await source.sendComment(text, for: episodeID, isPublic: publish,
                                                           position: position, account: owner)
                } catch LibraryError.expired {
                    library.reportExpiredSession(source)
                    throw LibraryError.expired
                }
                guard owner == library.account else { return }
                draft = ""
                isPublic = false
                confirmation = message
                if publish { reload += 1 }
            } catch LibraryError.expired where library.needsReauthentication {
                // The sign-in prompt replaces the composer until the same account returns.
                return
            } catch let rejection as CommentRejection {
                if owner == library.account { failure = rejection.message }
            } catch let error as URLError where error.code == .notConnectedToInternet {
                if owner == library.account { failure = AppLocalization.string("No connection. Try again.") }
            } catch {
                guard owner == library.account else { return }
                failure = AppLocalization.string("Couldn’t confirm delivery. Sending again may create a duplicate.")
                if publish { reload += 1 }
            }
        }
    }
}

private struct CommentRow: View {
    let comment: EpisodeComment

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let author = comment.author { Text(verbatim: author).font(.headline) }
                Text(comment.date, format: .dateTime.day().month().year())
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Text(verbatim: comment.text)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }
}
