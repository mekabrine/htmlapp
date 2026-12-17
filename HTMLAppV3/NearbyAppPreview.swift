import SwiftUI
import UIKit
import WebKit

/// Builds the square picture that rides along with every Nearby offer, so the
/// receiver sees what they're getting before they accept.
///
/// The sender always loads each app's HTML in an isolated, offline web view,
/// waits for it to paint, and captures its home screen as a square. If a page
/// can't render in time, the app's icon and name are drawn instead, so an
/// offer never goes out without a picture.
@MainActor
enum NearbyPreviewImage {
    /// Output edge in pixels. Receivers accept squares up to 1024 px.
    static let side: CGFloat = 600
    /// Must match `NearbyAppTransfer.maxPreviewBytes`.
    static let byteLimit = 150_000
    private static let gridLimit = 4

    struct Tile {
        let name: String
        let icon: UIImage?
        let render: UIImage?
    }

    /// Always returns JPEG data no larger than `byteLimit`.
    static func make(for apps: [SavedHTMLApp]) async -> Data {
        var tiles: [Tile] = []
        let shown = Array(apps.prefix(gridLimit))
        // Give multi-app offers a shorter per-page budget so they stay snappy.
        let budget: TimeInterval = shown.count > 1 ? 5 : 8
        for app in shown {
            let html = HTMLAppRuntimeBackend.sharedHTML(app.html, localID: app.id)
            let render = await NearbyPageRenderer.renderHomePage(html: html, timeout: budget)
            tiles.append(Tile(name: app.name, icon: UIImage(data: app.resolvedIconData), render: render))
        }
        let image = compose(tiles, extraCount: max(0, apps.count - shown.count))
        return encode(image)
    }

    // MARK: Composition

    static func compose(_ tiles: [Tile], extraCount: Int) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: side, height: side)
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let canvas = CGRect(origin: .zero, size: size)
            UIColor(white: 0.11, alpha: 1).setFill()
            context.fill(canvas)

            if tiles.count <= 1 {
                draw(tiles.first ?? Tile(name: "HTML app", icon: nil, render: nil), in: canvas, cornerRadius: 0)
                return
            }

            let gutter: CGFloat = 14
            let cell = (side - gutter * 3) / 2
            for (index, tile) in tiles.enumerated() {
                let column = CGFloat(index % 2)
                let row = CGFloat(index / 2)
                let frame = CGRect(x: gutter + column * (cell + gutter),
                                   y: gutter + row * (cell + gutter),
                                   width: cell, height: cell)
                draw(tile, in: frame, cornerRadius: 26)
            }
            if extraCount > 0 {
                let text = "+\(extraCount)" as NSString
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 30, weight: .bold),
                    .foregroundColor: UIColor.white
                ]
                let textSize = text.size(withAttributes: attributes)
                let pill = CGRect(x: side - textSize.width - 54, y: side - textSize.height - 40,
                                  width: textSize.width + 32, height: textSize.height + 14)
                UIColor.black.withAlphaComponent(0.6).setFill()
                UIBezierPath(roundedRect: pill, cornerRadius: pill.height / 2).fill()
                text.draw(at: CGPoint(x: pill.minX + 16, y: pill.minY + 7), withAttributes: attributes)
            }
        }
    }

    private static func draw(_ tile: Tile, in frame: CGRect, cornerRadius: CGFloat) {
        let clip = UIBezierPath(roundedRect: frame, cornerRadius: cornerRadius)
        UIGraphicsGetCurrentContext()?.saveGState()
        clip.addClip()
        if let render = tile.render {
            render.draw(in: aspectFill(render.size, into: frame))
        } else {
            drawFallback(tile, in: frame)
        }
        UIGraphicsGetCurrentContext()?.restoreGState()
    }

    /// Icon and name on a neutral card, used when a page can't render.
    private static func drawFallback(_ tile: Tile, in frame: CGRect) {
        UIColor(white: 0.17, alpha: 1).setFill()
        UIRectFill(frame)
        let iconSide = frame.width * 0.4
        let iconRect = CGRect(x: frame.midX - iconSide / 2, y: frame.midY - iconSide * 0.68,
                              width: iconSide, height: iconSide)
        let iconPath = UIBezierPath(roundedRect: iconRect, cornerRadius: iconSide * 0.225)
        UIGraphicsGetCurrentContext()?.saveGState()
        iconPath.addClip()
        if let icon = tile.icon {
            icon.draw(in: iconRect)
        } else {
            UIColor(white: 0.3, alpha: 1).setFill()
            UIRectFill(iconRect)
        }
        UIGraphicsGetCurrentContext()?.restoreGState()

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: max(16, frame.width * 0.065), weight: .semibold),
            .foregroundColor: UIColor.white,
            .paragraphStyle: paragraph
        ]
        let nameRect = CGRect(x: frame.minX + 16, y: iconRect.maxY + frame.height * 0.06,
                              width: frame.width - 32, height: frame.height * 0.14)
        (tile.name as NSString).draw(in: nameRect, withAttributes: attributes)
    }

    private static func aspectFill(_ size: CGSize, into frame: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0 else { return frame }
        let scale = max(frame.width / size.width, frame.height / size.height)
        let drawn = CGSize(width: size.width * scale, height: size.height * scale)
        // Anchor to the top so headers and titles stay visible.
        return CGRect(x: frame.midX - drawn.width / 2, y: frame.minY,
                      width: drawn.width, height: drawn.height)
    }

    // MARK: Encoding

    static func encode(_ image: UIImage) -> Data {
        var current = image
        for edge in [side, 480, 360] {
            if current.size.width > edge { current = resized(image, to: edge) }
            for quality in [0.74, 0.62, 0.5, 0.4] {
                if let data = current.jpegData(compressionQuality: quality), data.count <= byteLimit {
                    return data
                }
            }
        }
        // A 240 px JPEG at low quality is always far below the limit.
        return resized(image, to: 240).jpegData(compressionQuality: 0.35) ?? Data()
    }

    private static func resized(_ image: UIImage, to edge: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: edge, height: edge), format: format).image { _ in
            image.draw(in: CGRect(x: 0, y: 0, width: edge, height: edge))
        }
    }
}

/// Loads one app off screen in a square viewport and snapshots its first
/// screen. The page has no saved session, native bridge, persistent website
/// data, network access, or user interaction.
@MainActor
final class NearbyPageRenderer: NSObject, WKNavigationDelegate {
    /// Square viewport, close to a phone's width so layouts look natural.
    static let viewport = CGSize(width: 420, height: 420)

    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("NearbyPreview-" + UUID().uuidString)
    private lazy var resources = HTMLAppResourceScheme(root: root)
    private var webView: WKWebView?
    private var hostWindow: UIWindow?
    private var navigation: WKNavigation?
    private var continuation: CheckedContinuation<UIImage?, Never>?
    private var timeout: Task<Void, Never>?

    static func renderHomePage(html: String, timeout: TimeInterval) async -> UIImage? {
        let renderer = NearbyPageRenderer()
        return await withCheckedContinuation { continuation in
            renderer.start(html: html, timeout: timeout, continuation: continuation)
        }
    }

    private func start(html: String, timeout seconds: TimeInterval, continuation: CheckedContinuation<UIImage?, Never>) {
        self.continuation = continuation
        timeout = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) } catch { return }
            self?.captureOrFinish()
            // Hard stop in case the snapshot itself never returns.
            do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
            self?.finish(nil)
        }

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(resources, forURLScheme: HTMLAppResourceScheme.scheme)
        configuration.userContentController.addUserScript(
            WKUserScript(source: Self.inertNativeStub, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        )
        let webView = WKWebView(frame: CGRect(origin: .zero, size: Self.viewport), configuration: configuration)
        webView.navigationDelegate = self
        webView.isUserInteractionEnabled = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.isOpaque = true
        self.webView = webView
        attachOffscreen(webView)

        let remoteRules = #"[{"trigger":{"url-filter":"^(https?|wss?|ftp)://"},"action":{"type":"block"}}]"#
        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "HTMLAppNearbyPreviewOffline", encodedContentRuleList: remoteRules
        ) { [weak self] list, _ in
            Task { @MainActor in
                guard let self, let webView = self.webView, self.continuation != nil else { return }
                // The CSP below blocks the network even if the rule list fails.
                if let list { webView.configuration.userContentController.add(list) }
                let source = Self.restrictNetwork(in: html)
                self.navigation = self.resources.loadDocument(
                    source, packageRuntime: HTMLAppDocumentMode.usesPackageRuntime(source),
                    into: webView, legacyBaseURL: nil
                )
                if self.navigation == nil { self.finish(nil) }
            }
        }
    }

    /// WebKit only paints views that are in a window. A window placed behind
    /// the app's main window renders normally but is never seen.
    private func attachOffscreen(_ webView: WKWebView) {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        guard let scene else { return }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: Self.viewport)
        window.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.normal.rawValue - 1)
        window.isUserInteractionEnabled = false
        let host = UIViewController()
        host.view.backgroundColor = .clear
        host.view.addSubview(webView)
        window.rootViewController = host
        window.isHidden = false
        hostWindow = window
    }

    /// Generated apps may call `HTMLAppNative` while starting up. Every call
    /// resolves to null here, so startup code reaches its first screen instead
    /// of throwing. Nothing reaches the device.
    private static let inertNativeStub = """
    (function(){
      if (window.HTMLAppNative) return;
      function inert(){
        return new Proxy(function(){}, {
          get: function(_, key){
            if (key === 'then' || typeof key === 'symbol') return undefined;
            return inert();
          },
          apply: function(){ return Promise.resolve(null); }
        });
      }
      try { Object.defineProperty(window, 'HTMLAppNative', { value: inert(), configurable: true }); } catch (_) {}
    })();
    """

    private static func restrictNetwork(in html: String) -> String {
        let policy = """
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline' 'unsafe-eval' htmlapp-resource:; style-src 'unsafe-inline' htmlapp-resource:; img-src data: blob: htmlapp-resource:; font-src data: htmlapp-resource:; media-src data: blob: htmlapp-resource:; connect-src 'none'; frame-src 'none'; form-action 'none'; base-uri 'none'">
        """
        var document = html
        if let head = document.range(of: #"<head\b[^>]*>"#, options: [.regularExpression, .caseInsensitive]),
           let documentRoot = document.range(of: #"<html\b[^>]*>"#, options: [.regularExpression, .caseInsensitive]),
           documentRoot.upperBound <= head.lowerBound,
           document[documentRoot.upperBound..<head.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            document.insert(contentsOf: policy, at: head.upperBound)
        } else {
            document = policy + document
        }
        return document
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard action.targetFrame?.isMainFrame == true, action.navigationType == .other,
              let url = action.request.url,
              url.absoluteString == "about:blank" || resources.isDocumentURL(url) else {
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard navigation === self.navigation, continuation != nil else { return }
        // Let fonts load and scripts paint their first screen before capturing.
        let settle = """
        try { if (document.fonts && document.fonts.ready) { await document.fonts.ready; } } catch (_) {}
        await new Promise(function(r){ requestAnimationFrame(function(){ requestAnimationFrame(r); }); });
        await new Promise(function(r){ setTimeout(r, 700); });
        return true;
        """
        webView.callAsyncJavaScript(settle, arguments: [:], in: nil, in: .defaultClient) { [weak self] _ in
            Task { @MainActor in self?.capture() }
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if navigation === self.navigation { finish(nil) }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        // A script error after the document loaded can still leave a usable screen.
        if navigation === self.navigation { capture() }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finish(nil)
    }

    /// On timeout, a page that has loaded but never settled may still have
    /// painted something worth showing.
    private func captureOrFinish() {
        if navigation != nil { capture() } else { finish(nil) }
    }

    private var capturing = false

    private func capture() {
        guard let webView, continuation != nil, !capturing else { return }
        capturing = true
        let configuration = WKSnapshotConfiguration()
        configuration.rect = CGRect(origin: .zero, size: Self.viewport)
        configuration.afterScreenUpdates = true
        webView.takeSnapshot(with: configuration) { [weak self] image, _ in
            Task { @MainActor in self?.finish(image) }
        }
    }

    private func finish(_ image: UIImage?) {
        guard let continuation else { return }
        self.continuation = nil
        timeout?.cancel()
        timeout = nil
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.removeFromSuperview()
        webView = nil
        hostWindow?.isHidden = true
        hostWindow = nil
        try? FileManager.default.removeItem(at: root)
        continuation.resume(returning: image)
    }
}
