import AppKit
import UniformTypeIdentifiers
import WebKit

private final class DocumentPreview: WKWebView {
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if !DocumentWindow.draggedFiles(sender).isEmpty, let window = window as? DocumentWindow {
            return window.draggingEntered(sender)
        }
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if !DocumentWindow.draggedFiles(sender).isEmpty, let window = window as? DocumentWindow {
            return window.draggingEntered(sender)
        }
        return super.draggingUpdated(sender)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if !DocumentWindow.draggedFiles(sender).isEmpty { return true }
        return super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if !DocumentWindow.draggedFiles(sender).isEmpty, let window = window as? DocumentWindow {
            return window.performDragOperation(sender)
        }
        return super.performDragOperation(sender)
    }
}

struct PreviewAnchor {
    let line: Int
    let column: Int
    let y: CGFloat

    var arguments: [String: Any] { ["line": line, "column": column, "y": y] }
}

final class PreviewController: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    private let page = Bundle.main.url(forResource: "Preview", withExtension: "html")
    private weak var document: TextDocument?
    private var ready = false
    var isReady: Bool { ready }
    var onReady: (() -> Void)?
    var onActivateLine: ((Int, Int, CGFloat) -> Void)?
    var onToggleTask: ((Int) -> Void)?

    private(set) lazy var webView: WKWebView = {
        let config = WKWebViewConfiguration()
        config.userContentController.add(PreviewMessageTarget(self), name: "sourceLine")
        config.userContentController.add(PreviewMessageTarget(self), name: "toggleTask")
        config.userContentController.addScriptMessageHandler(PlantUMLMessageTarget(document), contentWorld: .page, name: "plantuml")
        config.setURLSchemeHandler(PreviewResourceTarget(self), forURLScheme: "rw-image")
        let view = DocumentPreview(frame: .zero, configuration: config)
        view.registerForDraggedTypes(view.registeredDraggedTypes + [.fileURL])
        view.navigationDelegate = self
        // WebKit can load the bundled renderer and its assets. Document images use rw-image.
        if let page {
            view.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        }
        return view
    }()

    init(document: TextDocument) {
        self.document = document
    }

    func render(text: String, markdown: Bool, anchor: PreviewAnchor?) {
        guard ready else { return }
        evaluate("updatePreview(text, markdown, anchor)", [
            "text": text, "markdown": markdown, "anchor": anchor?.arguments as Any? ?? NSNull()
        ])
    }

    @MainActor
    func exportHTML(source: String) async throws -> String {
        guard ready, let assets = Bundle.main.resourceURL else { throw CocoaError(.fileReadUnknown) }
        let stage = try await webView.callAsyncJavaScript("""
            updatePreview(source, true, currentAnchor);
            await diagramQueue;
            return {
                body: content.innerHTML,
                css: document.querySelector('style').textContent,
                style: document.documentElement.style.cssText,
                images: [...new Set([...content.querySelectorAll('img[src^="rw-image:"]')]
                    .map(img => img.getAttribute('src')))]
            };
            """, arguments: ["source": source], in: nil, contentWorld: .page)
        guard let snapshot = stage as? [String: Any], let addresses = snapshot["images"] as? [String] else {
            throw CocoaError(.fileReadUnknown)
        }
        var images: [String: String] = [:]
        for address in addresses {
            guard let url = URL(string: address), let file = localResource(url),
                  let type = UTType(filenameExtension: file.pathExtension), type.conforms(to: .image),
                  let mime = type.preferredMIMEType, let data = try? Data(contentsOf: file) else { continue }
            images[address] = "data:" + mime + ";base64," + data.base64EncodedString()
        }
        let katex = assets.appendingPathComponent("Vendor/KaTeX")
        var mathCSS = try String(contentsOf: katex.appendingPathComponent("katex.min.css"), encoding: .utf8)
        let fonts = try FileManager.default.contentsOfDirectory(at: katex.appendingPathComponent("fonts"),
                                                                 includingPropertiesForKeys: nil)
        for font in fonts where font.pathExtension == "woff2" {
            let data = try Data(contentsOf: font)
            mathCSS = mathCSS.replacingOccurrences(of: "fonts/" + font.lastPathComponent,
                                                   with: "data:font/woff2;base64," + data.base64EncodedString())
        }
        let value = try await webView.callAsyncJavaScript("""
            const page = document.implementation.createHTMLDocument('Markdown');
            const copy = page.createElement('main');
            copy.id = 'document';
            copy.innerHTML = snapshot.body;
            for (const img of copy.querySelectorAll('img[src^="rw-image:"]')) {
                const data = images[img.getAttribute('src')];
                if (data) img.setAttribute('src', data);
                else img.removeAttribute('src');
            }
            for (const link of copy.querySelectorAll('a[href]')) {
                if (!/^(#|https?:|mailto:)/i.test(link.getAttribute('href'))) link.removeAttribute('href');
            }
            for (const control of copy.querySelectorAll('.column-resize, .row-resize, .diagram-tools')) control.remove();
            for (const diagram of copy.querySelectorAll('.diagram-view img')) diagram.removeAttribute('style');
            for (const task of copy.querySelectorAll('input[type="checkbox"]')) task.disabled = true;
            const encoding = page.createElement('meta');
            encoding.setAttribute('charset', 'utf-8');
            const policy = page.createElement('meta');
            policy.httpEquiv = 'Content-Security-Policy';
            policy.content = "default-src 'none'; style-src 'unsafe-inline'; font-src data:; img-src data:; base-uri 'none'";
            const css = page.createElement('style');
            css.textContent = mathCSS + '\\n' + snapshot.css;
            page.head.append(encoding, policy, css);
            page.documentElement.style.cssText = snapshot.style;
            page.body.append(copy);
            return '<!doctype html>\\n' + page.documentElement.outerHTML;
            """, arguments: ["images": images, "mathCSS": mathCSS, "snapshot": snapshot], in: nil, contentWorld: .page)
        guard let html = value as? String else { throw CocoaError(.fileWriteUnknown) }
        return html
    }

    func align(_ anchor: PreviewAnchor) {
        guard ready else { return }
        evaluate("alignPreview(anchor)", ["anchor": anchor.arguments])
    }

    func find(_ text: String, backwards: Bool) {
        guard ready, !text.isEmpty else { return }
        evaluate("window.find(text, false, backwards, true)", ["text": text, "backwards": backwards])
    }

    func headings(in source: String, _ completion: @escaping ([[String: Any]]) -> Void) {
        guard ready else { completion([]); return }
        webView.callAsyncJavaScript("return headingsIn(source)", arguments: ["source": source], in: nil, in: .page) { result in
            completion((try? result.get()) as? [[String: Any]] ?? [])
        }
    }

    func jumpToLine(_ line: Int) { evaluate("jumpToLine(line)", ["line": line]) }

    func setReadingLayout(_ margins: ReadingMargins, alignment: ReadingAlignment, paragraphIndent: Int) {
        guard ready else { return }
        evaluate("""
            const style = document.documentElement.style;
            style.setProperty('--reading-left', left + 'px');
            style.setProperty('--reading-right', right + 'px');
            style.setProperty('--reading-alignment', alignment);
            style.setProperty('--reading-paragraph-indent', indent + 'px');
            style.setProperty('--reading-paragraph-padding', Math.max(-indent, 0) + 'px');
            """, [
                "left": margins.left / webView.pageZoom,
                "right": margins.right / webView.pageZoom,
                "alignment": alignment.rawValue,
                "indent": paragraphIndent
            ])
    }

    func zoom(to level: CGFloat) {
        webView.pageZoom = level
        if ready { evaluate("setPreviewPageScale(scale)", ["scale": level]) }
    }

    func applyPalette(_ palette: ThemePalette, dark: Bool) {
        guard ready else { return }
        webView.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        evaluate("setPreviewTheme(colors, dark)", ["colors": palette.css, "dark": dark])
    }

    func refresh() {
        ready = false
        webView.reload()
    }

    private func evaluate(_ script: String, _ arguments: [String: Any]) {
        webView.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .page) { result in
            if case let .failure(error) = result { NSLog("Preview script: %@", error.localizedDescription) }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        ready = true
        zoom(to: webView.pageZoom)
        onReady?()
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == "toggleTask", let line = message.body as? Int {
            onToggleTask?(line)
            return
        }
        guard let location = message.body as? [String: Any], let line = location["line"] as? Int,
              let column = location["column"] as? Int, let y = location["y"] as? Double else { return }
        onActivateLine?(line, column, y * webView.pageZoom)
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = action.request.url else {
            decisionHandler(.cancel)
            return
        }
        if action.targetFrame?.isMainFrame == true, url.isFileURL,
           (url.host ?? "").isEmpty, url.query == nil, url.path == page?.path {
            decisionHandler(.allow)
            return
        }
        decisionHandler(.cancel)
        guard action.navigationType == .linkActivated else { return }
        if ["https", "http", "mailto"].contains(url.scheme ?? "") {
            NSWorkspace.shared.open(url)
        } else if url.scheme == "rw-image", let file = localResource(url) {
            NSWorkspace.shared.open(file)
        }
    }

    fileprivate func loadImage(_ task: WKURLSchemeTask) {
        guard let request = task.request.url,
              let file = localResource(request),
              let type = UTType(filenameExtension: file.pathExtension), type.conforms(to: .image),
              let data = try? Data(contentsOf: file) else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        task.didReceive(URLResponse(
            url: request, mimeType: type.preferredMIMEType, expectedContentLength: data.count,
            textEncodingName: nil
        ))
        task.didReceive(data)
        task.didFinish()
    }

    private func localResource(_ request: URL) -> URL? {
        guard let folder = document?.fileURL?.deletingLastPathComponent().resolvingSymlinksInPath(),
              let query = URLComponents(url: request, resolvingAgainstBaseURL: false)?.queryItems,
              let path = query.first(where: { $0.name == "path" })?.value,
              !path.hasPrefix("/") else { return nil }
        let file = folder.appendingPathComponent(path).resolvingSymlinksInPath().standardizedFileURL
        guard file.path.hasPrefix(folder.path.hasSuffix("/") ? folder.path : folder.path + "/") else { return nil }
        return file
    }
}

private final class PlantUMLMessageTarget: NSObject, WKScriptMessageHandlerWithReply {
    weak var document: TextDocument?

    init(_ document: TextDocument?) { self.document = document }

    func userContentController(
        _ controller: WKUserContentController, didReceive message: WKScriptMessage,
        replyHandler: @escaping (Any?, String?) -> Void
    ) {
        guard let source = message.body as? String else {
            replyHandler(nil, "Ожидался текст диаграммы.")
            return
        }
        PlantUML.render(source, document: document?.fileURL, reply: replyHandler)
    }
}

private final class PreviewResourceTarget: NSObject, WKURLSchemeHandler {
    weak var target: PreviewController?

    init(_ target: PreviewController) { self.target = target }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let target else {
            task.didFailWithError(URLError(.cancelled))
            return
        }
        target.loadImage(task)
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

private final class PreviewMessageTarget: NSObject, WKScriptMessageHandler {
    weak var target: PreviewController?

    init(_ target: PreviewController) { self.target = target }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}
