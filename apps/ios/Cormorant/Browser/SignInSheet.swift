import CormorantBrowser
import CormorantCore
import SwiftUI
import UIKit

/// Puts up a tab's sign-in sheet (`SiteSignIns.shown`) while the tab is on screen, over whatever else
/// is up (as handoffs are; a SwiftUI sheet on the browser screen can't come up while another is),
/// and takes it down when the tab isn't. Only the sheet's buttons and a swipe down answer it: taken
/// away with what it was on (the switcher closing under it), it comes back.
@MainActor
final class SignInPresenter {
    private weak var session: TabSession?
    private let favicons: FaviconStore
    /// The sheet up, or on its way up, for `shown`; held until it's answered or taken down.
    private var sheet: SignInHostingController?
    /// Waiting for a transition to end, or for UIKit to take a presentation it refused.
    private var isWaitingToPresent = false
    private var refusals = 0
    private var refusedPromptID: UUID?

    init(session: TabSession, favicons: FaviconStore) {
        self.session = session
        self.favicons = favicons
        observe()
    }

    /// The tab is gone (closed, or its Space left): its sheet goes with it.
    isolated deinit {
        sheet?.close()
    }

    private func observe() {
        withObservationTracking {
            _ = session?.signIns.shown
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.update()
                self?.observe()
            }
        }
    }

    private func update() {
        let prompt = session?.signIns.shown
        if let sheet, sheet.prompt.id != prompt?.id {
            // Answered, or the tab left the screen.
            self.sheet = nil
            sheet.close()
        }
        guard let prompt, sheet == nil, !isWaitingToPresent, let session else { return }
        // A new request gets its own tries.
        if refusedPromptID != prompt.id {
            refusedPromptID = prompt.id
            refusals = 0
        }
        // None yet: a restored tab can ask before the app's window is up.
        guard let top = HandoffPresenter.topViewController() else { return retrySoon() }
        // UIKit drops a presentation while another is coming up or going away (the last sheet
        // closing after Sign In, the switcher closing): present once it's done.
        if let transition = top.transitionCoordinator ?? top.presentedViewController?.transitionCoordinator {
            isWaitingToPresent = true
            let waits = transition.animate(alongsideTransition: nil) { [weak self] _ in
                self?.isWaitingToPresent = false
                self?.update()
            }
            // Not taken (the transition is ending): its completion won't come.
            if !waits {
                isWaitingToPresent = false
                retrySoon()
            }
            return
        }
        let signIns = session.signIns
        let sheet = SignInHostingController(prompt: prompt, favicons: favicons) { [weak signIns] answer in
            signIns?.answer(prompt.id, with: answer)
        } gone: { [weak self] gone in
            guard let self, self.sheet === gone else { return }
            self.sheet = nil
            update()
        }
        self.sheet = sheet
        top.present(sheet, animated: true)
        guard sheet.presentingViewController == nil else {
            refusals = 0
            return
        }
        // Refused with no transition to wait for.
        self.sheet = nil
        retrySoon()
    }

    /// Tries again in a moment, for a minute at most: the request stays up meanwhile, and showing it
    /// late beats never.
    private func retrySoon() {
        refusals += 1
        guard refusals <= 200 else { return }
        isWaitingToPresent = true
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            self?.isWaitingToPresent = false
            self?.update()
        }
    }
}

/// The sheet, sized to its content. Answers once: Sign In, Cancel, or a swipe down (Cancel). Gone any
/// other way, it says so instead (`gone`), unanswered.
final class SignInHostingController: UIHostingController<SignInSheet>, UISheetPresentationControllerDelegate {
    let prompt: SignInPrompt
    private var answer: ((SignInAnswer) -> Void)?
    private var gone: ((SignInHostingController) -> Void)?
    private var isSwipedDown = false
    /// Asked to close while still coming up, which UIKit ignores: closes once it's up.
    private var closesOnceShown = false

    init(prompt: SignInPrompt, favicons: FaviconStore, answer: @escaping (SignInAnswer) -> Void,
         gone: @escaping (SignInHostingController) -> Void) {
        self.prompt = prompt
        self.answer = answer
        self.gone = gone
        var end: (SignInAnswer) -> Void = { _ in }
        super.init(rootView: SignInSheet(prompt: prompt, favicons: favicons, onAnswer: { end($0) }))
        end = { [weak self] answer in self?.finish(answer) }
        sizingOptions = .preferredContentSize
        modalPresentationStyle = .pageSheet
        if let sheet = sheetPresentationController {
            sheet.delegate = self
            sheet.detents = [.custom { [weak self] context in
                guard let self, preferredContentSize.height > 0 else { return context.maximumDetentValue * 0.6 }
                return min(preferredContentSize.height, context.maximumDetentValue)
            }]
            sheet.prefersGrabberVisible = true
            sheet.prefersScrollingExpandsWhenScrolledToEdge = false
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        // Grey, so the fields (the grouped cell color) stand out from it in light mode.
        view.backgroundColor = .systemGroupedBackground
    }

    override var preferredContentSize: CGSize {
        didSet { sheetPresentationController?.animateChanges { sheetPresentationController?.invalidateDetents() } }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Also after a swipe down the user let go of: it sprang back.
        isSwipedDown = false
        if closesOnceShown { close() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // Only covered, by something presented on it (a handoff).
        guard presentedViewController == nil else { return }
        if isSwipedDown {
            finish(.cancel)
        } else if let gone {
            answer = nil
            self.gone = nil
            gone(self)
        }
    }

    func presentationControllerWillDismiss(_ presentationController: UIPresentationController) {
        isSwipedDown = true
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        finish(.cancel)
    }

    private func finish(_ answer: SignInAnswer) {
        let reply = self.answer
        self.answer = nil
        gone = nil
        reply?(answer)
        close()
    }

    /// Takes the sheet down, with anything presented on it, unanswered. Never anything under it.
    func close() {
        answer = nil
        gone = nil
        // Still coming up, or mid swipe-down (it may spring back): UIKit ignores a dismissal now.
        if isBeingPresented || isBeingDismissed {
            closesOnceShown = true
            return
        }
        closesOnceShown = false
        presentingViewController?.dismiss(animated: true)
    }
}

/// Who is asking, in large type; what the site calls itself, quoted and secondary; a warning when the
/// password would go as plain text or a different site from the page is asking; then the fields,
/// which AutoFill fills from Passwords.
struct SignInSheet: View {
    let prompt: SignInPrompt
    let favicons: FaviconStore
    let onAnswer: (SignInAnswer) -> Void

    @State private var username = ""
    @State private var password = ""
    @FocusState private var focus: Field?

    enum Field { case username, password }

    private var canSignIn: Bool { !username.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if prompt.isAnotherSite { anotherSiteWarning }
            if prompt.sendsPasswordInClear { plainTextWarning }
            if prompt.failed {
                Label("That username and password didn't work.", systemImage: "xmark.circle")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.red)
                    .padding(.leading, 4)
            }
            fields
            buttons
        }
        .padding(.horizontal, 20)
        .padding(.top, 28)
        .padding(.bottom, 16)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxHeight: .infinity, alignment: .top)
        .onAppear {
            username = prompt.username ?? ""
            // A different site asking: nothing to type into by reflex.
            guard !prompt.isAnotherSite else { return }
            focus = prompt.username == nil ? .username : .password
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                FaviconView(favicons: favicons, url: siteURL, host: prompt.host, side: 42, whitensDarkGlyphs: true)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Sign in to")
                        .font(.footnote.weight(.semibold))
                        .textCase(.uppercase)
                        .foregroundStyle(.secondary)
                    Text(prompt.address)
                        .font(.title2.bold())
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                        // Cut, it keeps its end: the domain that says who is asking.
                        .truncationMode(.head)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("SignIn.title")
            if let realm = prompt.realm {
                Text("The site calls this “\(realm)”")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .padding(.leading, 54)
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
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.body)
                .foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 2) {
                Text("A different site is asking for your password")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.red)
                Text("This isn't \(prompt.pageHost ?? "the page you're on"), the page you're on: something on it comes from this site. Don't sign in unless you expected it.")
                    .font(.subheadline)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 11)
        .padding(.horizontal, 14)
        .background(.red.opacity(0.12), in: .rect(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.red.opacity(0.4)))
        .accessibilityElement(children: .combine)
    }

    private var plainTextWarning: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "shield.slash")
            Text("\(Text("Not private.").fontWeight(.semibold)) This site uses http, so anyone on this network can read the password you send.")
        }
        .font(.subheadline)
        .foregroundStyle(.orange)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 11)
        .padding(.horizontal, 14)
        .background(.orange.opacity(0.13), in: .rect(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var fields: some View {
        VStack(spacing: 10) {
            FieldRow(label: "Username", focused: focus == .username) {
                TextField("Required", text: $username)
                    .textContentType(.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.asciiCapable)
                    .submitLabel(.next)
                    .focused($focus, equals: .username)
                    .onSubmit { focus = .password }
                    .accessibilityIdentifier("SignIn.username")
            }
            FieldRow(label: "Password", focused: focus == .password) {
                SecureField("Required", text: $password)
                    .textContentType(.password)
                    .submitLabel(.go)
                    .focused($focus, equals: .password)
                    .onSubmit { if canSignIn { onAnswer(.signIn(username: username, password: password)) } }
                    .accessibilityIdentifier("SignIn.password")
            }
        }
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            Button { onAnswer(.cancel) } label: {
                Text("Cancel").frame(maxWidth: .infinity, minHeight: 52)
            }
            .foregroundStyle(.primary)
            .background(.fill.tertiary, in: .capsule)
            .accessibilityIdentifier("SignIn.cancel")
            Button { onAnswer(.signIn(username: username, password: password)) } label: {
                Text("Sign In").frame(maxWidth: .infinity, minHeight: 52)
            }
            .foregroundStyle(Color(.brandCyanForeground))
            .background(Color(.brandCyan), in: .capsule)
            .opacity(canSignIn ? 1 : 0.4)
            .disabled(!canSignIn)
            .accessibilityIdentifier("SignIn.signIn")
        }
        .font(.body.weight(.semibold))
        .buttonStyle(.plain)
        .padding(.top, 4)
    }
}

/// A rounded field with its name in front.
private struct FieldRow<Field: View>: View {
    let label: String
    let focused: Bool
    @ViewBuilder let field: Field

    var body: some View {
        HStack(spacing: 12) {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(width: 84, alignment: .leading)
                .accessibilityHidden(true)
            field
                .accessibilityLabel(label)
        }
        .padding(.horizontal, 18)
        .frame(minHeight: 52)
        .background(Color(.secondarySystemGroupedBackground), in: .capsule)
        .overlay(Capsule().strokeBorder(Color(.brandCyan), lineWidth: focused ? 2 : 0))
    }
}
