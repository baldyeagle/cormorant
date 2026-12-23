import AppKit
import CormorantBrowser
import CormorantCore
import SwiftUI

/// A site asking the tab on screen for a username and password (`SiteSignIns.shown`), as a sheet over
/// the page only: the sidebar and other tabs still work, and the request waits on its tab while
/// another is shown. Who is asking comes first, in large type; what the site calls itself is quoted
/// and secondary; warnings come before the fields when the password would go as plain text or a
/// different site from the page is asking. Return signs in and Esc cancels.
struct SignInSheet: View {
    let prompt: SignInPrompt
    let favicons: FaviconStore
    let onAnswer: (SignInAnswer) -> Void

    @State private var username = ""
    @State private var password = ""
    @FocusState private var focus: Field?
    @Environment(\.colorScheme) private var colorScheme

    /// `card` when a different site is asking: the sheet takes the keys (Esc) without a field to
    /// type into by reflex, and none go to the page under it.
    enum Field { case card, username, password }

    private var canSignIn: Bool { !username.isEmpty }

    var body: some View {
        ZStack(alignment: .top) {
            // Takes the page's clicks while the sheet is up.
            Color.black.opacity(colorScheme == .dark ? 0.45 : 0.18)
                .contentShape(.rect)
                .onTapGesture {}
            card
                .frame(width: 440)
                .padding(.top, 96)
        }
        .clipShape(.rect(cornerRadius: 10))
        .onAppear {
            username = prompt.username ?? ""
            focus = prompt.isAnotherSite ? .card : prompt.username == nil ? .username : .password
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if prompt.isAnotherSite { anotherSiteWarning }
            if prompt.sendsPasswordInClear { plainTextWarning }
            if prompt.failed {
                Label("That username and password didn't work.", systemImage: "xmark.circle")
                    .foregroundStyle(.red)
            }
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("Username").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                    TextField("Required", text: $username)
                        .textContentType(.username)
                        .autocorrectionDisabled()
                        .focused($focus, equals: .username)
                        .onSubmit { focus = .password }
                }
                GridRow {
                    Text("Password").foregroundStyle(.secondary)
                    SecureField("Required", text: $password)
                        .textContentType(.password)
                        .focused($focus, equals: .password)
                        .onSubmit(signIn)
                }
            }
            .textFieldStyle(.roundedBorder)
            .padding(.top, 2)
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { onAnswer(.cancel) }
                    .keyboardShortcut(.cancelAction)
                Button("Sign In", action: signIn)
                    // Not from Username: Return there goes on to the password.
                    .keyboardShortcut(focus == .username ? nil : .defaultAction)
                    .tint(.signInCyan)
                    .disabled(!canSignIn)
            }
            .controlSize(.large)
            .padding(.top, 4)
        }
        .font(.body)
        .padding(22)
        // Only then: focusable, a click anywhere on it but a field would take focus from the fields.
        .focusable(prompt.isAnotherSite)
        .focused($focus, equals: .card)
        .focusEffectDisabled()
        .background(.regularMaterial, in: .rect(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.separator))
        .shadow(color: .black.opacity(0.28), radius: 30, y: 12)
    }

    private func signIn() {
        guard canSignIn else { return }
        onAnswer(.signIn(username: username, password: password))
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                SiteIcon(host: prompt.host, url: siteURL, favicons: favicons)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Sign in to")
                        .font(.caption.weight(.semibold))
                        .textCase(.uppercase)
                        .foregroundStyle(.secondary)
                    Text(prompt.address)
                        .font(.title2.bold())
                        .lineLimit(2)
                        // Cut, it keeps its end: the domain that says who is asking.
                        .truncationMode(.head)
                        .textSelection(.enabled)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            if let realm = prompt.realm {
                Text("The site calls this “\(realm)”")
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .padding(.leading, 50)
            }
        }
    }

    private var siteURL: URL? {
        var parts = URLComponents()
        parts.scheme = prompt.sendsPasswordInClear ? "http" : "https"
        parts.host = prompt.host
        return parts.url
    }

    private var anotherSiteWarning: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 2) {
                Text("A different site is asking for your password")
                    .fontWeight(.semibold)
                    .foregroundStyle(.red)
                Text("This isn't \(prompt.pageHost ?? "the page you're on"), the page you're on: something on it comes from this site. Don't sign in unless you expected it.")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.red.opacity(0.12), in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.red.opacity(0.4)))
        .accessibilityElement(children: .combine)
    }

    private var plainTextWarning: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "shield.slash")
            Text("\(Text("Not private.").fontWeight(.semibold)) This site uses http, so anyone on this network can read the password you send.")
        }
        .foregroundStyle(.orange)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.orange.opacity(0.13), in: .rect(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }
}

/// The site's icon, or its initial on a color of its own (the iPhone's tab-list tint) until one arrives.
private struct SiteIcon: View {
    let host: String
    let url: URL?
    let favicons: FaviconStore

    var body: some View {
        Group {
            if let icon = favicons.icon(for: url) {
                Image(decorative: icon, scale: 2).resizable().scaledToFit()
            } else {
                Self.tint(for: host).overlay {
                    Text(host.replacing(/^www\./, with: "").first.map { String($0).uppercased() } ?? "")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: 38, height: 38)
        .clipShape(.rect(cornerRadius: 9, style: .continuous))
        .accessibilityHidden(true)
    }

    /// djb2 over the host: the same color on every launch, and the iPhone's `HostTint`.
    private static func tint(for host: String) -> Color {
        let hash = host.unicodeScalars.reduce(UInt64(5381)) { ($0 << 5) &+ $0 &+ UInt64($1.value) }
        return Color(hue: Double(hash % 360) / 360, saturation: 0.45, brightness: 0.75)
    }
}

private extension ShapeStyle where Self == Color {
    /// Cormorant's cyan (the iPhone's light `BrandCyan`), dark enough for the button's white text in
    /// either appearance.
    static var signInCyan: Color { Color(.displayP3, red: 0, green: 0.561, blue: 0.583) }
}
