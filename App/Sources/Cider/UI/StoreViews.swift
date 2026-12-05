import SwiftUI
import WebKit

/// Epic Games Store or GOG: sign in, see the library, install games.
struct StoreView: View {
    @Environment(AppModel.self) private var model
    let kind: StoreKind
    @State private var search = ""

    var body: some View {
        let account = model.storeAccounts[kind]
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                header(account)
                if let error = model.storeErrors[kind] {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                if account != nil {
                    library
                } else if model.storeLoading.contains(kind) {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 200)
                } else {
                    signedOut
                }
            }
            .padding(34)
        }
        .navigationTitle(kind.name)
        .task(id: kind) { model.refreshStore(kind) }
    }

    private func header(_ account: String?) -> some View {
        HStack(spacing: 16) {
            StoreBadge(kind: kind, size: 56)
            VStack(alignment: .leading, spacing: 3) {
                Text(kind.name).font(.largeTitle.weight(.bold))
                Text(account.map { String(localized: "Signed in as \($0)") } ?? String(localized: "Not signed in"))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if account != nil {
                Button { model.refreshStore(kind) } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    .buttonStyle(.glassy)
                    .disabled(model.storeLoading.contains(kind))
                Menu {
                    Button("Sign Out", role: .destructive) { model.signOutStore(kind) }
                } label: { Image(systemName: "ellipsis").frame(width: 20, height: 20) }
                    .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.glassy).fixedSize()
            }
        }
    }

    private var signedOut: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(kind == .epic
                 ? "Sign in to see your Epic Games library, including the free games you've claimed, and install them in Cider."
                 : "Sign in to see your GOG library and install your games in Cider.")
                .font(.title3).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button { model.storeLogin = kind } label: {
                Label("Sign In to \(kind.name)", systemImage: "person.crop.circle")
            }
            .buttonStyle(.prominentLarge)
            Text("Cider uses the same open-source tools as the Heroic launcher (legendary and gogdl). Your password goes only to \(kind.name).")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(cornerRadius: 22)
    }

    private var games: [StoreGame] {
        let all = model.storeLibraries[kind] ?? []
        return search.isEmpty ? all : all.filter { $0.title.localizedCaseInsensitiveContains(search) }
    }

    @ViewBuilder
    private var library: some View {
        HStack {
            SectionHeader(title: "Your games", subtitle: String((model.storeLibraries[kind] ?? []).count))
            Spacer()
            TextField("Search", text: $search)
                .textFieldStyle(.roundedBorder)
                .frame(width: 220)
        }
        if model.storeLoading.contains(kind) && model.storeLibraries[kind] == nil {
            HStack { ProgressView(); Text("Loading your library…").foregroundStyle(.secondary) }
                .frame(maxWidth: .infinity, minHeight: 160)
        } else if games.isEmpty {
            Text(search.isEmpty ? "No Windows games in this library." : "No games match.")
                .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 120)
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 160, maximum: 200), spacing: 22, alignment: .top)],
                      alignment: .leading, spacing: 26) {
                ForEach(games) { StoreGameCard(game: $0) }
            }
        }
    }
}

private struct StoreGameCard: View {
    @Environment(AppModel.self) private var model
    let game: StoreGame

    var body: some View {
        let installed = model.installedEntry(game)
        let downloading = model.storeDownload?.game == game ? model.storeDownload : nil
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .bottom) {
                Group {
                    if let url = game.cover {
                        AsyncImage(url: url) { $0.resizable().aspectRatio(contentMode: .fill) } placeholder: { LoadingShimmer() }
                    } else if let url = game.banner {
                        ZStack {
                            AsyncImage(url: url) { $0.resizable().aspectRatio(contentMode: .fill).blur(radius: 24) } placeholder: { Color.clear }
                            AsyncImage(url: url) { $0.resizable().aspectRatio(contentMode: .fit) } placeholder: { LoadingShimmer() }
                        }
                    } else {
                        GeneratedPoster(name: game.title, seed: game.title.hashValue)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                if let downloading {
                    VStack(spacing: 4) {
                        ProgressView(value: downloading.finishing ? nil : downloading.progress).tint(.cider)
                        Text(downloading.finishing ? "Finishing…" : "\(Int(downloading.progress * 100)) %")
                            .font(.caption.weight(.semibold)).monospacedDigit()
                    }
                    .padding(10)
                    .background(.black.opacity(0.6))
                    .foregroundStyle(.white)
                }
            }
            .aspectRatio(3 / 4, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.12)))

            Text(game.title).font(.callout.weight(.semibold)).lineLimit(2)
            if let installed {
                Button {
                    model.selection = .library
                    withAnimation(.spring(duration: 0.55, bounce: 0.15)) { model.selectedGameID = installed.numericID }
                } label: { Label("In Library", systemImage: "checkmark.circle.fill").frame(maxWidth: .infinity) }
                .buttonStyle(.glassyCompact)
            } else if downloading != nil {
                Button("Stop") { model.cancelStoreDownload() }
                    .buttonStyle(.glassyCompact).frame(maxWidth: .infinity)
            } else {
                Button { model.installStoreGame(game) } label: {
                    Label("Install", systemImage: "arrow.down.circle").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassyCompact)
                .disabled(model.storeDownload != nil)
            }
        }
    }
}

struct StoreBadge: View {
    let kind: StoreKind
    var size: CGFloat = 30
    var body: some View {
        Text(verbatim: kind == .epic ? "E" : "G")
            .font(.system(size: size * 0.5, weight: .heavy, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                .fill(kind == .epic ? Color(white: 0.16) : Color(red: 0.49, green: 0.16, blue: 0.67)))
    }
}

/// The store's own sign-in page. Cider only reads the one-time code the page hands back.
struct StoreLoginSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let kind: StoreKind

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                StoreBadge(kind: kind, size: 24)
                Text("Sign In to \(kind.name)").font(.headline)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(12)
            Divider()
            StoreLoginWebView(kind: kind) { code in model.finishStoreLogin(kind, code: code) }
        }
        .frame(width: 520, height: 720)
    }
}

private struct StoreLoginWebView: NSViewRepresentable {
    let kind: StoreKind
    let onCode: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(kind: kind, onCode: onCode) }

    func makeNSView(context: Context) -> WKWebView {
        // A fresh, non-persistent session: nothing is kept after signing in.
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.load(URLRequest(url: StoreClient.loginURL(kind)))
        return web
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let kind: StoreKind
        let onCode: (String) -> Void
        private var done = false

        init(kind: StoreKind, onCode: @escaping (String) -> Void) {
            self.kind = kind
            self.onCode = onCode
        }

        private func deliver(_ code: String) {
            guard !done, !code.isEmpty else { return }
            done = true
            DispatchQueue.main.async { self.onCode(code) }
        }

        /// GOG redirects to embed.gog.com/on_login_success?code=…
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if kind == .gog, let url = action.request.url, url.host == "embed.gog.com",
               url.path.hasPrefix("/on_login_success"),
               let code = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "code" })?.value {
                deliver(code)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        /// Epic ends on a page whose text is JSON with an "authorizationCode".
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard kind == .epic, let url = webView.url, url.path.contains("/id/api/redirect") else { return }
            webView.evaluateJavaScript("document.body.innerText") { result, _ in
                guard let text = result as? String, let data = text.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let code = obj["authorizationCode"] as? String else { return }
                self.deliver(code)
            }
        }
    }
}
