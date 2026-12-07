import SwiftUI

/// About & help pages. The ranking page describes Roam's actual scoring (`roam-category-v1`);
/// privacy, terms and support describe what this build really does, without invented links.
struct HelpView: View {
    let topic: HelpTopic

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                    VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                        Text(section.title).font(.roamTitle(.title3)).accessibilityAddTraits(.isHeader)
                        ForEach(section.paragraphs, id: \.self) { paragraph in
                            Text(paragraph).font(.body).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .roamCard()
                }
                links
            }
            .padding()
        }
        .background(Theme.groupedCanvas)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .screenIdentifier("help-\(topic.rawValue)")
    }

    /// The published policy and the support address, from build configuration. Release always has them.
    @ViewBuilder private var links: some View {
        switch topic {
        case .privacy:
            if let url = PublicLinks.privacyPolicyURL {
                Link(destination: url) { Label("Read the full privacy policy", systemImage: "arrow.up.right.square") }
                    .font(.body.weight(.semibold))
                    .frame(minHeight: Theme.minimumHitTarget)
                    .tapID("help-privacy-policy-link")
            }
        case .support, .terms:
            if let email = PublicLinks.supportEmail, let url = PublicLinks.supportMailURL {
                VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                    Text("Contact").font(.roamTitle(.title3)).accessibilityAddTraits(.isHeader)
                    Text("Email Roam's support for account, privacy or safety help, or about a moderation decision. Include your handle, never your password.")
                        .font(.body).fixedSize(horizontal: false, vertical: true)
                    Link(destination: url) { Label(email, systemImage: "envelope") }
                        .font(.body.weight(.semibold))
                        .frame(minHeight: Theme.minimumHitTarget)
                        .tapID("help-support-email")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .roamCard()
            }
        case .ranking:
            EmptyView()
        }
    }

    private var title: String {
        switch topic {
        case .ranking: return "How Roam works"
        case .privacy: return "Privacy"
        case .terms: return "Terms of use"
        case .support: return "Support"
        }
    }

    private struct HelpSection {
        let title: String
        let paragraphs: [String]
    }

    private var sections: [HelpSection] {
        switch topic {
        case .ranking:
            return [
                HelpSection(title: "Seven separate rankings", paragraphs: [
                    "Food & Drink, Outdoors, Day Trips, Culture, Nightlife, Activities and Stays are ranked separately. A place is only ever compared with your own places in the same category.",
                    "No one else's ratings change your scores.",
                ]),
                HelpSection(title: "How a score is set", paragraphs: [
                    "Ranking is optional. When you rank a place you say whether you liked it, thought it was fine or didn't like it, then compare it with places you gave the same answer. Each comparison halves the remaining range, so a long list needs only a few choices.",
                    "Scores come from where a place sits: liked places score 6.7 to 10.0, fine places 3.4 to 6.6, and places you didn't like 0.0 to 3.3. Your first liked place is 8.4; with two it's 10.0 and 6.7. Scores move as your list grows, and other categories never change.",
                ]),
                HelpSection(title: "Ties, Skip and Undo", paragraphs: [
                    "Too tough means the two places are a tie: tied places share one score and rank, and more places in a tie don't change its score.",
                    "Skip stops comparing and places it approximately, without making it a tie. You can rank again any time. Undo steps back through choices before you save.",
                ]),
                HelpSection(title: "What gets shared", paragraphs: [
                    "Each place you log goes to the people you choose: friends, only you, or everyone. Your friends see it under that trip in their Friends tab, or under Home if it isn't on a trip.",
                    "You can change who sees a visit, or edit its note, photos or date, at any time. Removing a ranking keeps your visits, notes and photos.",
                ]),
                HelpSection(title: "Travel counts", paragraphs: [
                    "Your globe, countries, cities and New this year count places you've logged a visit to, whether or not they're still ranked. Saved places and your home city don't count.",
                    "New this year counts each place once, in the year of its earliest known visit. Visits with an unknown date aren't counted.",
                ]),
            ]
        case .privacy:
            return [
                HelpSection(title: "What other people see", paragraphs: [
                    "Anyone signed in can see your name, handle, photo, bio and wishlist. Each visit, with its rating, note and photos, is seen only by the audience you chose: friends, only you, or everyone. Blocked people see none of it.",
                    "Lists stay private until you share them. Friends see the visits you let them see, grouped by country, but not your planned places.",
                ]),
                HelpSection(title: "What stays private", paragraphs: [
                    "Private notes, your email address and sign-in details, your settings, your reports, who you've blocked or muted, and unsaved drafts are only visible to you. Drafts and caches stay on this device until you save, discard or sign out.",
                    "Photos have location and other metadata removed on your device before upload.",
                ]),
                HelpSection(title: "App activity and crashes", paragraphs: [
                    "To find bugs and keep Roam fast, the app sends our own servers a record of how it's used and how it's running, linked to your account: the screens you open and buttons you tap, how long things take, errors, crash reports, and your app version, iOS version and iPhone model. There's no outside analytics company.",
                    "What you type (notes, comments, searches, passwords), your location and your photos aren't part of it. It's deleted after 30 days.",
                ]),
            ] + (BuildChannel.isTestBuild ? [
                // The bug button is TestFlight-only, so this is too.
                HelpSection(title: "Bug reports", paragraphs: [
                    "A bug report sends what you write, the screenshots or recordings you attach, and what you did just before, linked to your account. Each report is also posted on Roam's public GitHub page, without your name or email, so check your screenshots don't show anything private.",
                ]),
            ] : []) + [
                HelpSection(title: "Location", paragraphs: [
                    "Roam asks for your location only to sort or search near you. Everything works without it, including your globe.",
                ]),
                HelpSection(title: "Deleting your account", paragraphs: [
                    "Deleting your account hides your profile at once and then permanently deletes your rankings, visits, notes, photos, lists, friends, likes, comments and posts. Text you've already shared outside Roam can't be recalled.",
                ]),
            ]
        case .terms:
            return [
                HelpSection(title: "Using Roam", paragraphs: [
                    "Share your own experiences honestly. Don't post spam, harassment, other people's private information or content you don't have the right to share.",
                    "You can report places, posts, comments, photos and people. Reports are stored for review. Repeated or serious misuse may lead to content or accounts being removed.",
                ]),
                HelpSection(title: "Your content", paragraphs: [
                    "You keep ownership of what you post. Posting it lets the people you chose view it in Roam until you remove it or delete your account.",
                ]),
            ]
        case .support:
            return [
                HelpSection(title: "Reporting a problem", paragraphs: [
                    "Use Report on a place, post, comment, photo or profile. Your reports and their status are in Settings › Your reports. A report shows as reviewed only after someone has actually reviewed it.",
                ]),
                HelpSection(title: "Reporting a bug", paragraphs: [
                    BuildChannel.isTestBuild
                        ? "Tap the red bug button at the top of any screen. It attaches a screenshot of where you were, which you can remove, and you can add more from Photos. Reports are posted publicly on Roam's GitHub page without your name or email."
                        : "Email us below with what went wrong and what you were doing. A screenshot helps.",
                ]),
                HelpSection(title: "Account help", paragraphs: [
                    "If you use email and forget your password, sign out and choose Forgot password? on the email sign-in screen to get a reset code. Accounts that use Sign in with Apple are managed through Apple.",
                ]),
            ]
        }
    }
}
