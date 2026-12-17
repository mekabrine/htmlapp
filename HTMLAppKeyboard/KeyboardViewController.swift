import UIKit
import WebKit

/// Hosts the HTML keyboard a saved HTMLApp published. The page talks to the
/// text field through window.HTMLAppKeyboard; it has no network access and
/// no access to HTMLApp's other data.
final class KeyboardViewController: UIInputViewController, WKScriptMessageHandler, WKNavigationDelegate {
    private var webView: WKWebView?
    private var heightConstraint: NSLayoutConstraint?
    private var placeholder: UIView?
    private var deleteRepeat: Timer?

    override func viewDidLoad() {
        super.viewDidLoad()
        HTMLAppKeyboardStore.markSeen()
        if let definition = HTMLAppKeyboardStore.load() {
            loadKeyboard(definition)
        } else {
            showPlaceholder()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        HTMLAppKeyboardStore.markSeen()
        pushContext()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        deleteRepeat?.invalidate()
        deleteRepeat = nil
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        pushContext()
    }

    override func selectionDidChange(_ textInput: UITextInput?) {
        super.selectionDidChange(textInput)
        pushContext()
    }

    // MARK: Keyboard page

    private func loadKeyboard(_ definition: HTMLAppKeyboardDefinition) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let controller = configuration.userContentController
        controller.add(WeakMessageProxy(self), name: "htmlappKeyboard")
        controller.addUserScript(WKUserScript(source: Self.bridgeScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let blockNetwork = #"[{"trigger":{"url-filter":"^(https?|wss?|ftp)://"},"action":{"type":"block"}}]"#
        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "HTMLAppKeyboardOffline", encodedContentRuleList: blockNetwork
        ) { [weak self] list, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                if let list { controller.add(list) }
                self.installWebView(configuration: configuration, definition: definition)
            }
        }
    }

    private func installWebView(configuration: WKWebViewConfiguration, definition: HTMLAppKeyboardDefinition) {
        let webView = WKWebView(frame: view.bounds, configuration: configuration)
        webView.navigationDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.topAnchor.constraint(equalTo: view.topAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        setHeight(definition.height)
        self.webView = webView
        webView.loadHTMLString(definition.html, baseURL: nil)
    }

    private func setHeight(_ value: Double) {
        let height = CGFloat(min(HTMLAppKeyboardStore.maximumHeight, max(HTMLAppKeyboardStore.minimumHeight, value)))
        if let heightConstraint {
            heightConstraint.constant = height
        } else {
            let constraint = view.heightAnchor.constraint(equalToConstant: height)
            constraint.priority = UILayoutPriority(999)
            constraint.isActive = true
            heightConstraint = constraint
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        pushContext()
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        // The keyboard page never navigates away.
        decisionHandler(navigationAction.navigationType == .other ? .allow : .cancel)
    }

    // MARK: Bridge

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let action = body["action"] as? String else { return }
        let proxy = textDocumentProxy
        switch action {
        case "insertText":
            if let text = body["text"] as? String, !text.isEmpty { proxy.insertText(String(text.prefix(2_000))) }
        case "deleteBackward":
            let count = max(1, min(200, body["count"] as? Int ?? 1))
            for _ in 0..<count { proxy.deleteBackward() }
        case "deleteRepeatStart":
            proxy.deleteBackward()
            deleteRepeat?.invalidate()
            deleteRepeat = Timer.scheduledTimer(withTimeInterval: 0.09, repeats: true) { [weak self] _ in
                self?.textDocumentProxy.deleteBackward()
                self?.pushContext()
            }
        case "deleteRepeatEnd":
            deleteRepeat?.invalidate()
            deleteRepeat = nil
        case "moveCursor":
            let offset = max(-500, min(500, body["offset"] as? Int ?? 0))
            proxy.adjustTextPosition(byCharacterOffset: offset)
        case "nextKeyboard":
            advanceToNextInputMode()
        case "dismiss":
            dismissKeyboard()
        case "haptic":
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case "setHeight":
            if let value = body["height"] as? Double { setHeight(value) }
        default:
            break
        }
        pushContext()
    }

    /// Sends the text around the cursor and keyboard traits to the page.
    private func pushContext() {
        guard let webView else { return }
        let proxy = textDocumentProxy
        let returnKey: String
        switch proxy.returnKeyType ?? .default {
        case .go: returnKey = "go"
        case .search: returnKey = "search"
        case .send: returnKey = "send"
        case .done: returnKey = "done"
        case .next: returnKey = "next"
        case .join: returnKey = "join"
        case .route: returnKey = "route"
        case .continue: returnKey = "continue"
        default: returnKey = "return"
        }
        var selected = ""
        if #available(iOS 16.0, *) { selected = proxy.selectedText ?? "" }
        let context: [String: Any] = [
            "before": String((proxy.documentContextBeforeInput ?? "").suffix(500)),
            "after": String((proxy.documentContextAfterInput ?? "").prefix(500)),
            "selected": String(selected.prefix(500)),
            "returnKeyType": returnKey,
            "hasFullAccess": hasFullAccess,
            "needsGlobeKey": needsInputModeSwitchKey,
            "dark": textDocumentProxy.keyboardAppearance == .dark || traitCollection.userInterfaceStyle == .dark
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: context),
              let json = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("window.HTMLAppKeyboard && window.HTMLAppKeyboard._update(\(json));")
    }

    private static let bridgeScript = """
    (function(){
      const post = (action, extra) => {
        try { window.webkit.messageHandlers.htmlappKeyboard.postMessage(Object.assign({action}, extra || {})); } catch (_) {}
      };
      let context = {before:'', after:'', selected:'', returnKeyType:'return', hasFullAccess:false, needsGlobeKey:true, dark:false};
      const api = {
        insertText: (text) => post('insertText', {text: String(text ?? '')}),
        deleteBackward: (count) => post('deleteBackward', {count: Number(count) || 1}),
        startDeleteRepeat: () => post('deleteRepeatStart'),
        stopDeleteRepeat: () => post('deleteRepeatEnd'),
        moveCursor: (offset) => post('moveCursor', {offset: Math.trunc(Number(offset) || 0)}),
        nextKeyboard: () => post('nextKeyboard'),
        dismiss: () => post('dismiss'),
        haptic: () => post('haptic'),
        setHeight: (height) => post('setHeight', {height: Number(height) || 260}),
        documentContextBeforeInput: () => context.before,
        documentContextAfterInput: () => context.after,
        selectedText: () => context.selected,
        get returnKeyType() { return context.returnKeyType; },
        get hasFullAccess() { return context.hasFullAccess; },
        get needsGlobeKey() { return context.needsGlobeKey; },
        get isDark() { return context.dark; },
        _update: (next) => {
          context = Object.assign(context, next || {});
          document.documentElement.dataset.htmlappKeyboardTheme = context.dark ? 'dark' : 'light';
          window.dispatchEvent(new CustomEvent('htmlapp:keyboard-context', {detail: Object.assign({}, context)}));
        }
      };
      Object.defineProperty(window, 'HTMLAppKeyboard', {value: Object.freeze(api), configurable: false});
      document.addEventListener('contextmenu', (event) => event.preventDefault());
      const style = document.createElement('style');
      style.textContent = 'html,body{-webkit-user-select:none;user-select:none;-webkit-touch-callout:none;-webkit-tap-highlight-color:transparent;touch-action:manipulation;margin:0;overflow:hidden;}';
      document.documentElement.appendChild(style);
    })();
    """

    // MARK: No keyboard yet

    private func showPlaceholder() {
        setHeight(200)
        let label = UILabel()
        label.text = "No HTML keyboard yet.\nOpen HTMLApp and ask Forge to build one."
        label.numberOfLines = 0
        label.textAlignment = .center
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.textColor = .secondaryLabel
        let globe = UIButton(type: .system)
        globe.setImage(UIImage(systemName: "globe"), for: .normal)
        globe.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
        globe.isHidden = !needsInputModeSwitchKey
        let stack = UIStackView(arrangedSubviews: [label, globe])
        stack.axis = .vertical
        stack.spacing = 14
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 20)
        ])
        placeholder = stack
    }
}

/// Breaks the WKUserContentController → handler retain cycle.
private final class WeakMessageProxy: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}
