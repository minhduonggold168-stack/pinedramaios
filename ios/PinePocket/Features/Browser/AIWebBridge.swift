import Foundation
import WebKit

/// Safe JSON bridge connecting PineRing's local AI to the live `WKWebView` via `callAsyncJavaScript`.
/// Enforces mandatory user confirmation before any password, payment, or destructive action.
@MainActor
final class AIWebBridge: ObservableObject {
    @Published var pendingConfirmation: PendingWebConfirmation?

    private weak var browserStore: BrowserStore?
    private var confirmationContinuation: CheckedContinuation<Bool, Never>?

    func bind(browserStore: BrowserStore) {
        self.browserStore = browserStore
    }

    func resolveConfirmation(approved: Bool) {
        let cont = confirmationContinuation
        confirmationContinuation = nil
        pendingConfirmation = nil
        cont?.resume(returning: approved)
    }

    func executeCommand(action: String, args: [String: Any]) async -> String {
        guard let store = browserStore else {
            return encodeResult(["ok": false, "error": "Trình duyệt chưa sẵn sàng."])
        }
        switch action {
        case "web_open":
            let url = (args["url"] as? String) ?? ""
            return await webOpen(url: url, store: store)
        case "web_read_dom":
            let maxChars = (args["max_chars"] as? Int) ?? 2000
            return await webReadDOM(maxChars: max(200, min(4000, maxChars)), store: store)
        case "web_click":
            let elementID = (args["id"] as? Int) ?? Int((args["id"] as? String) ?? "") ?? -1
            return await webClick(id: elementID, store: store)
        case "web_type":
            let elementID = (args["id"] as? Int) ?? Int((args["id"] as? String) ?? "") ?? -1
            let text = (args["text"] as? String) ?? ""
            let submit = (args["submit"] as? Bool) ?? false
            return await webType(id: elementID, text: text, submit: submit, store: store)
        case "web_scroll":
            let direction = (args["direction"] as? String) ?? "down"
            let amount = (args["amount"] as? Double) ?? 520
            return await webScroll(direction: direction, amount: amount, store: store)
        case "web_extract":
            let selector = (args["selector"] as? String) ?? ""
            return await webExtract(selector: selector, store: store)
        default:
            return encodeResult(["ok": false, "error": "Lệnh web không hợp lệ: \(action)"])
        }
    }

    private func webOpen(url: String, store: BrowserStore) async -> String {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return encodeResult(["ok": false, "error": "Thiếu địa chỉ URL."])
        }
        store.navigateActiveTab(to: trimmed)
        try? await Task.sleep(nanoseconds: 900_000_000)
        let currentURL = store.activeTab?.urlString ?? trimmed
        let currentTitle = store.activeTab?.title ?? currentURL
        return encodeResult(["ok": true, "action": "web_open", "url": currentURL, "title": currentTitle])
    }

    private func webReadDOM(maxChars: Int, store: BrowserStore) async -> String {
        guard let webView = store.activeWebView() else {
            return encodeResult(["ok": false, "error": "Chưa mở trang web nào."])
        }
        let script = """
        const root = document.body;
        if (!root) return JSON.stringify({ url: location.href, title: document.title, text: '', nodes: [] });
        const selectors = 'a[href], button, input, textarea, select, [role="button"], [role="link"]';
        const elements = Array.from(document.querySelectorAll(selectors));
        const nodes = [];
        let nextId = 1;
        const sensitiveRx = /(password|passwd|mật khẩu|mat khau|otp|pin|card|cvv|billing|checkout|thanh toán|thanh toan|pay now|mua ngay|chuyển khoản|delete|remove|destroy|xóa|xoa|hủy tài khoản)/i;
        for (const el of elements) {
          if (nodes.length >= 60) break;
          const rect = el.getBoundingClientRect();
          if (rect.width < 4 || rect.height < 4) continue;
          const style = window.getComputedStyle(el);
          if (style.visibility === 'hidden' || style.display === 'none' || style.opacity === '0') continue;
          const id = nextId++;
          el.setAttribute('data-pinering-id', String(id));
          const tag = el.tagName.toLowerCase();
          const type = (el.getAttribute('type') || '').toLowerCase();
          const label = (el.innerText || el.getAttribute('aria-label') || el.getAttribute('placeholder') || el.getAttribute('value') || '').replace(/\\s+/g, ' ').trim().slice(0, 64);
          const meta = [type, el.getAttribute('name') || '', el.getAttribute('id') || '', label].join(' ');
          const sensitive = type === 'password' || sensitiveRx.test(meta);
          nodes.push({ id, tag, type: type || undefined, label: label || tag, sensitive });
        }
        const clone = root.cloneNode(true);
        clone.querySelectorAll('script, style, noscript, svg, template').forEach(n => n.remove());
        const text = (clone.innerText || clone.textContent || '').replace(/\\n{3,}/g, '\\n\\n').trim().slice(0, maxChars);
        return JSON.stringify({ url: location.href, title: document.title, text, nodes });
        """
        do {
            let raw = try await webView.callAsyncJavaScript(
                script,
                arguments: ["maxChars": maxChars],
                in: nil,
                contentWorld: .page
            )
            if let str = raw as? String {
                return str
            }
            return encodeResult(["ok": true, "raw": String(describing: raw ?? "")])
        } catch {
            return encodeResult(["ok": false, "error": error.localizedDescription])
        }
    }

    private func inspectElementSensitivity(id: Int, webView: WKWebView) async -> (found: Bool, label: String, riskCategory: String?) {
        let script = """
        const el = document.querySelector('[data-pinering-id="' + String(targetId) + '"]');
        if (!el) return JSON.stringify({ found: false, label: '', risk: null });
        const form = el.closest('form');
        const type = (el.getAttribute('type') || '').toLowerCase();
        const label = (el.innerText || el.getAttribute('aria-label') || el.getAttribute('placeholder') || el.getAttribute('name') || el.tagName).replace(/\\s+/g, ' ').trim().slice(0, 80);
        const context = [
          type,
          el.getAttribute('name') || '',
          el.getAttribute('id') || '',
          el.getAttribute('href') || '',
          label,
          form ? (form.getAttribute('action') || '') : ''
        ].join(' ').toLowerCase();
        let risk = null;
        if (type === 'password' || /(password|passwd|mật khẩu|mat khau|otp|2fa|sign in|log in|đăng nhập)/.test(context)) {
          risk = 'Mật khẩu / Đăng nhập';
        } else if (/(payment|checkout|thanh toán|thanh toan|pay now|credit card|debit|cvv|billing|mua ngay|chuyển khoản|place order)/.test(context)) {
          risk = 'Thanh toán / Giao dịch';
        } else if (/(delete|remove|destroy|erase|deactivate|unsubscribe|xóa|xoa|hủy tài khoản|cancel account)/.test(context)) {
          risk = 'Xóa dữ liệu';
        }
        return JSON.stringify({ found: true, label, risk });
        """
        guard let raw = try? await webView.callAsyncJavaScript(
            script,
            arguments: ["targetId": id],
            in: nil,
            contentWorld: .page
        ) as? String,
              let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (false, "", nil)
        }
        let found = (obj["found"] as? Bool) ?? false
        let label = (obj["label"] as? String) ?? ""
        let risk = obj["risk"] as? String
        return (found, label, risk)
    }

    private func requestUserConfirmation(action: String, targetLabel: String, url: String, risk: String, detail: String) async -> Bool {
        if confirmationContinuation != nil {
            resolveConfirmation(approved: false)
        }
        pendingConfirmation = PendingWebConfirmation(
            action: action,
            targetLabel: targetLabel,
            urlString: url,
            riskCategory: risk,
            detail: detail
        )
        return await withCheckedContinuation { continuation in
            self.confirmationContinuation = continuation
        }
    }

    private func webClick(id: Int, store: BrowserStore) async -> String {
        guard id > 0, let webView = store.activeWebView() else {
            return encodeResult(["ok": false, "error": "Thiếu id phần tử hoặc chưa mở trang web."])
        }
        let info = await inspectElementSensitivity(id: id, webView: webView)
        guard info.found else {
            return encodeResult(["ok": false, "error": "Không tìm thấy phần tử #\(id). Hãy chạy web_read_dom trước."])
        }
        let currentURL = store.activeTab?.urlString ?? ""
        if let risk = info.riskCategory {
            let approved = await requestUserConfirmation(
                action: "web_click",
                targetLabel: info.label,
                url: currentURL,
                risk: risk,
                detail: "AI muốn bấm vào \"\(info.label)\" trên trang hiện tại."
            )
            if !approved {
                return encodeResult(["ok": false, "cancelled": true, "reason": "Người dùng từ chối thao tác \(risk)."])
            }
        }
        let script = """
        const el = document.querySelector('[data-pinering-id="' + String(targetId) + '"]');
        if (!el) return JSON.stringify({ ok: false, error: 'missing' });
        el.scrollIntoView({ block: 'center', behavior: 'instant' });
        el.click();
        return JSON.stringify({ ok: true, id: targetId });
        """
        do {
            let raw = try await webView.callAsyncJavaScript(
                script,
                arguments: ["targetId": id],
                in: nil,
                contentWorld: .page
            )
            return (raw as? String) ?? encodeResult(["ok": true, "id": id])
        } catch {
            return encodeResult(["ok": false, "error": error.localizedDescription])
        }
    }

    private func webType(id: Int, text: String, submit: Bool, store: BrowserStore) async -> String {
        guard id > 0, let webView = store.activeWebView() else {
            return encodeResult(["ok": false, "error": "Thiếu id ô nhập liệu hoặc chưa mở trang web."])
        }
        let info = await inspectElementSensitivity(id: id, webView: webView)
        guard info.found else {
            return encodeResult(["ok": false, "error": "Không tìm thấy ô nhập #\(id)."])
        }
        let currentURL = store.activeTab?.urlString ?? ""
        if let risk = info.riskCategory {
            let approved = await requestUserConfirmation(
                action: "web_type",
                targetLabel: info.label,
                url: currentURL,
                risk: risk,
                detail: submit
                    ? "AI muốn điền và gửi dữ liệu vào \"\(info.label)\"."
                    : "AI muốn điền nội dung vào \"\(info.label)\"."
            )
            if !approved {
                return encodeResult(["ok": false, "cancelled": true, "reason": "Người dùng từ chối nhập liệu \(risk)."])
            }
        }
        let script = """
        const el = document.querySelector('[data-pinering-id="' + String(targetId) + '"]');
        if (!el) return JSON.stringify({ ok: false, error: 'missing' });
        el.focus();
        const proto = Object.getPrototypeOf(el);
        const setter = Object.getOwnPropertyDescriptor(proto, 'value')?.set;
        if (setter) { setter.call(el, inputValue); } else { el.value = inputValue; }
        el.dispatchEvent(new Event('input', { bubbles: true }));
        el.dispatchEvent(new Event('change', { bubbles: true }));
        if (shouldSubmit && el.form) {
          if (typeof el.form.requestSubmit === 'function') el.form.requestSubmit();
          else el.form.submit();
        }
        return JSON.stringify({ ok: true, id: targetId, submitted: Boolean(shouldSubmit) });
        """
        do {
            let raw = try await webView.callAsyncJavaScript(
                script,
                arguments: ["targetId": id, "inputValue": text, "shouldSubmit": submit],
                in: nil,
                contentWorld: .page
            )
            return (raw as? String) ?? encodeResult(["ok": true, "id": id])
        } catch {
            return encodeResult(["ok": false, "error": error.localizedDescription])
        }
    }

    private func webScroll(direction: String, amount: Double, store: BrowserStore) async -> String {
        guard let webView = store.activeWebView() else {
            return encodeResult(["ok": false, "error": "Chưa mở trang web nào."])
        }
        let delta: Double
        switch direction.lowercased() {
        case "up": delta = -abs(amount)
        case "top": delta = -100000
        case "bottom": delta = 100000
        default: delta = abs(amount)
        }
        let script = """
        window.scrollBy({ top: scrollDelta, behavior: 'smooth' });
        return JSON.stringify({ ok: true, scrollY: Math.round(window.scrollY) });
        """
        do {
            let raw = try await webView.callAsyncJavaScript(
                script,
                arguments: ["scrollDelta": delta],
                in: nil,
                contentWorld: .page
            )
            return (raw as? String) ?? encodeResult(["ok": true])
        } catch {
            return encodeResult(["ok": false, "error": error.localizedDescription])
        }
    }

    private func webExtract(selector: String, store: BrowserStore) async -> String {
        guard let webView = store.activeWebView() else {
            return encodeResult(["ok": false, "error": "Chưa mở trang web nào."])
        }
        let script = """
        const target = (cssSel && cssSel.length > 0 ? document.querySelector(cssSel) : null)
          || document.querySelector('article')
          || document.querySelector('main')
          || document.body;
        if (!target) return '';
        const clone = target.cloneNode(true);
        clone.querySelectorAll('script, style, noscript, iframe, svg, [hidden], [aria-hidden="true"]').forEach(n => n.remove());
        return (clone.innerText || clone.textContent || '').trim();
        """
        do {
            let raw = try await webView.callAsyncJavaScript(
                script,
                arguments: ["cssSel": selector],
                in: nil,
                contentWorld: .page
            )
            let text = (raw as? String) ?? ""
            let url = store.activeTab?.urlString ?? ""
            let framed = try? PinePocketCoreBridge.shared.frameBrowserContent(
                sourceURL: url,
                rawHTMLOrText: text,
                maxChars: 2800
            )
            return encodeResult([
                "ok": true,
                "url": url,
                "content": framed?.framedText ?? String(text.prefix(2800))
            ])
        } catch {
            return encodeResult(["ok": false, "error": error.localizedDescription])
        }
    }

    private func encodeResult(_ dict: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let str = String(data: data, encoding: .utf8) else {
            return "{\"ok\":false}"
        }
        return str
    }
}
