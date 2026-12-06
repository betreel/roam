import SwiftUI

/// A friend's log as its own page, from its comment button: the log as it is on the Friends tab, then the comments as
/// plain rows (their picture, name and how long ago, then what they said), and a round field pinned at the bottom
/// with a send arrow. Long-press a comment to delete yours or report someone else's.
struct LogPostView: View {
    /// The comment field's height on one line.
    private static let rowHeight: CGFloat = 46
    private static let sendSize: CGFloat = 32
    /// The gap below and to the right of the send circle: half the difference, so it's centred on one line.
    private static let sendInset: CGFloat = (rowHeight - sendSize) / 2

    let visitID: UUID
    /// Puts the cursor in the comment field as it opens.
    var focusComment = false

    @Environment(AppServices.self) private var services
    @Environment(SessionStore.self) private var session
    @Environment(ActivityChangeStore.self) private var changes
    @Environment(AppRouter.self) private var router
    @State private var model: ActivityDetailModel?
    @State private var commentToDelete: Comment?
    @State private var reportTarget: ReportTarget?
    @FocusState private var composerFocused: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                if let model, let item = model.item {
                    ActivityCardView(item: item, compact: false, actions: AnyView(actions(model, item: item)),
                                     onDoubleTap: { if !item.likedByViewer { Task { await model.setLike(true) } } })
                } else if model?.isUnavailable == true {
                    EmptyStateView(systemImage: "eye.slash", title: "This isn't available",
                                   message: "It was removed, or you can no longer see it.")
                } else {
                    SkeletonCards(count: 1)
                }
                if let model { list(model) }
            }
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.vertical, Theme.Spacing.m)
        }
        .scrollDismissesKeyboard(.interactively)
        // Tapping anywhere off the field puts the keyboard away (buttons on the page still work).
        .simultaneousGesture(TapGesture().onEnded { composerFocused = false })
        .safeAreaInset(edge: .bottom, spacing: 0) { if let model, model.item != nil { composer(model) } }
        .background(Roam.paper)
        // The comment field sits at the bottom, where the tab bar would be.
        .roamTabBar(hidden: true)
        .navigationTitle("Post")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if model == nil {
                let model = ActivityDetailModel(activityID: visitID, service: services.feed)
                // Opens straight away (and offline) on the post as the Friends feed last saw it.
                if let me = session.userID,
                   let saved = services.storage.read([ActivityItem].self, name: "friends-feed", userID: me)?.first(where: { $0.id == visitID }) {
                    model.seed(saved)
                }
                self.model = model
            }
            await model?.load()
            if focusComment { composerFocused = true }
        }
        .onDisappear { if let item = model?.item { changes.publish(item) } }
        .confirmationDialog("Delete your comment?", isPresented: Binding(get: { commentToDelete != nil }, set: { if !$0 { commentToDelete = nil } }),
                            titleVisibility: .visible, presenting: commentToDelete) { comment in
            Button("Delete", role: .destructive) { Task { await model?.deleteComment(comment) } }
        }
        .sheet(item: $reportTarget) { ReportSheet(target: $0, title: "Report comment") }
        .onChange(of: model?.authError) { _, error in if let error { _ = session.handle(error) } }
        .screenIdentifier("log-post")
    }

    /// Like and comment, as on the Friends tab; comment puts the cursor in the field.
    private func actions(_ model: ActivityDetailModel, item: ActivityItem) -> some View {
        HStack(spacing: Theme.Spacing.m) {
            Spacer(minLength: 0)
            LikeButton(liked: item.likedByViewer, count: item.likeCount, pending: model.likePending, tint: .white) {
                Task { await model.setLike(!item.likedByViewer) }
            }
            Button { composerFocused = true } label: {
                HStack(spacing: 4) { Image(systemName: "bubble.right"); Text("\(item.commentCount)") }
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .frame(minWidth: Theme.minimumHitTarget, minHeight: Theme.minimumHitTarget)
            }.tapID("logpostview.bubble-right")
            .buttonStyle(.plain)
            .accessibilityLabel("Comment")
        }
    }

    @ViewBuilder private func list(_ model: ActivityDetailModel) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            // The author's note comes first, as a comment like any other (no "Comments" heading).
            if let item = model.item, !item.note.isEmpty {
                commentRow(author: item.author, date: item.publishedAt, body: item.note)
                    .accessibilityIdentifier("log-note")
            }
            if let error = model.commentsError ?? model.loadError {
                InlineRetryView(message: error) { Task { await model.load() } }
            }
            if model.commentsLoaded && model.comments.isEmpty && (model.item?.note ?? "").isEmpty {
                VStack(spacing: Theme.Spacing.xs) {
                    Text("No comments yet").font(.headline)
                    Text("Start the conversation.").font(.subheadline).foregroundStyle(Roam.inkMuted)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, Theme.Spacing.l)
                .accessibilityIdentifier("comments-empty")
            } else if !model.commentsLoaded && model.commentsError == nil && model.loadError == nil {
                SkeletonResults(kind: .people, rows: 3)
            }
            ForEach(model.comments) { comment in
                row(comment, deleting: model.deletingCommentID == comment.id)
            }
            if model.commentsCursor != nil {
                Button(model.loadingMoreComments ? "Loading…" : "Show more") { Task { await model.loadMoreComments() } }.tapID("logpostview.loading")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Roam.inkMuted)
                    .disabled(model.loadingMoreComments)
                    .frame(minHeight: Theme.minimumHitTarget)
            }
        }
    }

    /// One comment: their picture, name and how long ago, then what they said.
    private func commentRow(author: MemberSummary, date: Date, body: String, deleting: Bool = false) -> some View {
        // The picture centred on the name and first line, so a one-line comment sits centred beside it.
        HStack(alignment: .commentLead, spacing: Theme.Spacing.m) {
            AvatarView(member: author, size: 36)
                .onTapGesture { TapRecorder.named("logpostview.commentrow"); router.push(.member(author.id)) }
            // No extra gap under the name: it sits from the message as one line of it sits from the next.
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: Theme.Spacing.s) {
                    Text(author.displayName).font(.subheadline.weight(.semibold))
                    Text(date.formatted(.relative(presentation: .named))).font(.caption).foregroundStyle(Roam.inkMuted)
                }
                Text(body).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            }
            .commentLead(body: .subheadline, spacing: 0)
            Spacer(minLength: 0)
            if deleting { ProgressView() }
        }
        .contentShape(Rectangle())
    }

    private func row(_ comment: Comment, deleting: Bool) -> some View {
        commentRow(author: comment.author, date: comment.createdAt, body: comment.body, deleting: deleting)
        .contextMenu {
            if comment.isOwn {
                Button(role: .destructive) { commentToDelete = comment } label: { Label("Delete", systemImage: "trash") }
            } else {
                Button { reportTarget = .comment(comment.id) } label: { Label("Report", systemImage: "flag") }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("comment-\(comment.id.uuidString)")
    }

    private func composer(_ model: ActivityDetailModel) -> some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            if let error = model.postError {
                Text(model.pending != nil ? "\(error) Send tries again." : error)
                    .font(.footnote).foregroundStyle(Theme.destructive)
                    .accessibilityIdentifier("comment-error")
            }
            // A pill on one line, a rounded box beyond. The send circle stays centred top to bottom, rising as the
            // comment grows.
            HStack(alignment: .center, spacing: Theme.Spacing.xs) {
                TextField("Add a comment", text: $model.draft, axis: .vertical)
                    .lineLimit(1...4)
                    .focused($composerFocused)
                    .disabled(model.isPosting)
                    // Less than the field's height, so one line is exactly `rowHeight` tall and the circle's maths holds.
                    .padding(.vertical, 10)
                    .frame(minHeight: Self.rowHeight)
                    .accessibilityIdentifier("comment-field")
                Button {
                    Task { if await model.post() { composerFocused = false } }
                } label: {
                    Group {
                        if model.isPosting { ProgressView().tint(Roam.paper) } else { Image(systemName: "arrow.up").font(.footnote.weight(.bold)) }
                    }
                    // The page's own colour on an ink circle: white on black, and black on white in dark mode.
                    .foregroundStyle(Roam.paper)
                    .frame(width: Self.sendSize, height: Self.sendSize)
                    .background(Circle().fill(model.canPost ? Roam.ink : Roam.inkFaint))
                }
                .buttonStyle(.plain)
                .disabled(!model.canPost)
                .accessibilityLabel(model.pending != nil ? "Retry sending comment" : "Send comment")
                .tapID("comment-send")
            }
            .padding(.leading, Theme.Spacing.l)
            // The same gap to its right as below it.
            .padding(.trailing, Self.sendInset)
            // Solid, lifted off the comments by a soft shadow. A generous radius: one line reads as a full pill.
            .background(RoundedRectangle(cornerRadius: 26, style: .circular).fill(Roam.paperRaised))
            .shadow(color: .black.opacity(0.12), radius: 12, y: 2)
        }
        // No band behind it; inset from the screen's curved corners, and clear of the keyboard when it's up.
        .padding(.horizontal, Theme.Spacing.xl)
        .padding(.top, Theme.Spacing.s)
        .padding(.bottom, Theme.Spacing.s)
    }
}
