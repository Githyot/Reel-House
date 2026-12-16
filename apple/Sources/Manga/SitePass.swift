import SwiftUI
import WebKit

/// A text source that answers 403 / 503 (a bot check such as Cloudflare, "try to open in webview"): the site opens
/// here in a browser, the person passes the check, and its cookies with this browser's User-Agent go to the core
/// (`set_site_pass`, src/sitepass.rs), which sends them on every request of the plugin to that site. The Qt app does
/// the same on Android with the System WebView.
struct SitePassSheet: View {
    let site: URL
    let done: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var web = WKWebView()

    var body: some View {
        NavigationStack {
            SiteWebView(web: web, url: site)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle(site.host() ?? "")
                .navigationBarTitleDisplayMode(.inline)
                .safeAreaInset(edge: .top) {
                    Text(T("Pass the site's check (wait for the page or tap the box), then tap Done."))
                        .font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .pageMargins().padding(.vertical, 6)
                        .background(.bar)
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(T("Cancel")) { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button(T("Done")) { save() } }
                }
        }
    }

    private func save() {
        let host = site.host() ?? ""
        let base = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        web.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
            let mine = cookies.filter { c in
                let d = c.domain.hasPrefix(".") ? String(c.domain.dropFirst()) : c.domain
                return d == host || d == base || host.hasSuffix("." + d) || d.hasSuffix("." + base)
            }
            let cookie = mine.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
            web.evaluateJavaScript("navigator.userAgent") { ua, _ in
                Core.shared.cmd(["cmd": "set_site_pass", "url": site.absoluteString, "cookie": cookie, "ua": (ua as? String) ?? ""]) { _ in
                    done()
                }
                dismiss()
            }
        }
    }
}

private struct SiteWebView: UIViewRepresentable {
    let web: WKWebView
    let url: URL
    func makeUIView(context: Context) -> WKWebView {
        web.allowsBackForwardNavigationGestures = true
        web.load(URLRequest(url: url))
        return web
    }
    func updateUIView(_ v: WKWebView, context: Context) {}
}

enum SitePass {
    /// The list error of a text source that a pass in the browser can fix.
    static func needed(_ error: String) -> Bool {
        error.range(of: #"\b(403|503)\b|webview|cloudflare|just a moment"#, options: [.regularExpression, .caseInsensitive]) != nil
    }
}

extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}
