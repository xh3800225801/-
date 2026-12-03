//
//  WebShellView.swift
//  Reloc · Lens parameters 客户端
//
//  WebView 壳：加载 https://520.xn--yet25u.top/
//  网页里的 js/native-bridge.js 会检测 window.webkit.messageHandlers.lpSave，
//  检测到就把「下载 / 分享」的文件通过 postMessage 交给这里保存到相册。
//
//  实况照片（Live Photo）= JPEG/HEIC + 配对 MOV，App 收到两次回调后按同名配对，
//  用 PHAssetCreationRequest 的 .photo + .pairedVideo 一起写，相册里就是可播放的实况。
//

import SwiftUI
import WebKit
import Photos

struct WebShellView: UIViewRepresentable {

    let homeURL = URL(string: "https://520.xn--yet25u.top/")!

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.websiteDataStore = .default()

        // 注册保存通道（名字必须与 native-bridge.js 里的 lpSave 一致）
        let ucc = WKUserContentController()
        ucc.add(context.coordinator, name: "lpSave")
        cfg.userContentController = ucc

        let web = WKWebView(frame: .zero, configuration: cfg)
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        web.allowsBackForwardNavigationGestures = true
        web.scrollView.contentInsetAdjustmentBehavior = .never

        // 网页有防盗链，补齐 Referer / UA
        var req = URLRequest(url: homeURL)
        req.setValue(homeURL.absoluteString, forHTTPHeaderField: "Referer")
        web.load(req)

        context.coordinator.web = web
        context.coordinator.requestPhotoPermission()
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    // MARK: - Coordinator

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {

        weak var web: WKWebView?
        let saver = PhotoSaver()

        // ---- 相册权限 ----
        func requestPhotoPermission() {
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { _ in }
        }

        // ---- 接收网页发来的文件 ----
        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            guard message.name == "lpSave",
                  let body = message.body as? [String: Any],
                  let name = body["name"] as? String,
                  let b64  = body["data"] as? String,
                  let data = Data(base64Encoded: b64, options: .ignoreUnknownCharacters)
            else { return }

            let mime = (body["mime"] as? String) ?? ""
            let ext  = (name as NSString).pathExtension.lowercased()

            // 按文件名归类，等配对
            saver.enqueue(fileName: name, ext: ext, mime: mime, data: data)
        }

        // ---- 保持在 App 内，不跳 Safari ----
        func webView(_ webView: WKWebView,
                     decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy)) {
            guard let url = action.request.url else { decisionHandler(.allow); return }
            let scheme = (url.scheme ?? "").lowercased()
            if !["http", "https", "about", "data", "blob", "file"].contains(scheme) {
                UIApplication.shared.open(url); decisionHandler(.cancel); return
            }
            decisionHandler(.allow)
        }

        // ---- window.open / target=_blank ----
        func webView(_ webView: WKWebView,
                     createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction,
                     windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let u = action.request.url { webView.load(URLRequest(url: u)) }
            return nil
        }

        // ---- 文件选择（<input type=file> 选照片/视频） ----
        func webView(_ webView: WKWebView,
                     runOpenPanelWith parameters: WKOpenPanelParameters,
                     initiatedByFrame frame: WKFrameInfo,
                     completionHandler: @escaping ([URL]?) -> Void) {
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.image, .movie, .data])
            picker.allowsMultipleSelection = parameters.allowsMultipleSelection
            picker.delegate = OpenPanelDelegate.shared
            OpenPanelDelegate.shared.completion = completionHandler
            if let vc = webView.window?.rootViewController {
                vc.present(picker, animated: true)
            } else {
                completionHandler(nil)
            }
        }

        // ---- alert / confirm / prompt ----
        func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo,
                     completionHandler: @escaping () -> Void) {
            present(title: nil, message: message, actions: [("好", completionHandler)])
        }

        func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo,
                     completionHandler: @escaping (Bool) -> Void) {
            present(title: nil, message: message, actions: [("取消", { completionHandler(false) }),
                                                             ("确定", { completionHandler(true) })])
        }

        private func present(title: String?, message: String, actions: [(String, () -> Void)]) {
            let vc = UIAlertController(title: title, message: message, preferredStyle: .alert)
            for (t, h) in actions {
                vc.addAction(UIAlertAction(title: t, style: .default) { _ in h() })
            }
            webViewTopVC()?.present(vc, animated: true)
        }

        private func webViewTopVC() -> UIViewController? {
            let scene = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }.first
            var vc = scene?.windows.first(where: \.isKeyWindow)?.rootViewController
            while let p = vc?.presentedViewController { vc = p }
            return vc
        }
    }
}

// MARK: - 文件选择代理

final class OpenPanelDelegate: NSObject, UIDocumentPickerDelegate {
    static let shared = OpenPanelDelegate()
    var completion: (([URL]?) -> Void)?

    func documentPicker(_ controller: UIDocumentPickerViewController,
                        didPickDocumentsAt urls: [URL]) {
        completion?(urls)
        completion = nil
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        completion?(nil)
        completion = nil
    }
}