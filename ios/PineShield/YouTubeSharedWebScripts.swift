import CryptoKit
import Foundation
import UIKit
import WebKit

enum YouTubeSharedWebScripts {
    private static let adBlockRulePrefix = "PinePlayYouTubeAdRules"

    /// Nền tối #0F0F0F dùng chung cho màn hình khởi động, cửa sổ và trình duyệt.
    static let backgroundColor = UIColor(red: 15.0 / 255.0, green: 15.0 / 255.0, blue: 15.0 / 255.0, alpha: 1)

    /// Mã nhận diện gắn với nội dung bộ luật: đổi luật thì mã đổi và bộ luật được biên dịch lại.
    static let adBlockRuleIdentifier: String = {
        let digest = SHA256.hash(data: Data(adBlockContentRulesJSON.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "\(adBlockRulePrefix)-\(hex.prefix(16))"
    }()

    /// Lấy bộ luật đã lưu đệm, chỉ biên dịch khi chưa có. Luôn trả kết quả trên luồng chính.
    @MainActor
    static func loadAdBlockRuleList(completion: @escaping @MainActor (WKContentRuleList?) -> Void) {
        guard let store = WKContentRuleListStore.default() else {
            completion(nil)
            return
        }
        let identifier = adBlockRuleIdentifier
        store.lookUpContentRuleList(forIdentifier: identifier) { cached, _ in
            DispatchQueue.main.async {
                if let cached {
                    completion(cached)
                    return
                }
                store.compileContentRuleList(
                    forIdentifier: identifier,
                    encodedContentRuleList: adBlockContentRulesJSON
                ) { compiled, error in
                    DispatchQueue.main.async {
                        if let error {
                            DiagnosticLogger.shared.log("Biên dịch bộ luật lỗi: \(error.localizedDescription)")
                        }
                        completion(compiled)
                        removeOutdatedRuleLists(from: store, keeping: identifier)
                    }
                }
            }
        }
    }

    @MainActor
    private static func removeOutdatedRuleLists(from store: WKContentRuleListStore, keeping current: String) {
        store.getAvailableContentRuleListIdentifiers { identifiers in
            DispatchQueue.main.async {
                for old in identifiers ?? [] where old.hasPrefix(adBlockRulePrefix) && old != current {
                    store.removeContentRuleList(forIdentifier: old) { _ in }
                }
            }
        }
    }

    /// Đưa lựa chọn của người dùng vào trang, chạy được cả khi trang đang mở.
    static func optionsScript(hidePlayables: Bool, hidePaidPromotion: Bool, autoSkipAds: Bool) -> String {
        """
        (function () {
          try {
            window.__pineOptions = {
              hidePlayables: \(hidePlayables),
              hidePaidPromotion: \(hidePaidPromotion),
              autoSkipAds: \(autoSkipAds)
            };
            var root = document.documentElement;
            if (root) {
              root.setAttribute('data-pine-hide-playables', window.__pineOptions.hidePlayables ? '1' : '0');
              root.setAttribute('data-pine-hide-paid', window.__pineOptions.hidePaidPromotion ? '1' : '0');
            }
            if (window.__pineRunFeedCleanup) window.__pineRunFeedCleanup();
          } catch (e) {}
        })();
        """
    }

    // Phát hiện video đứng hình và chỉ thử phục hồi MỘT lần cho mỗi video. Không tải lại trang.
    static let playbackWatchdogJS = """
    (function () {
      try {
        if (window.__pineWatchdogInstalled) return;
        window.__pineWatchdogInstalled = true;

        var TICK = 500;
        var STALL_LIMIT = 2500;
        var timer = null;
        var video = null;
        var lastTime = 0;
        var lastProgressAt = 0;
        var lastTickAt = 0;
        var recoveredKey = '';
        var reportedKey = '';

        window.__pineVideoKey = function () {
          try {
            var id = new URLSearchParams(location.search).get('v');
            return id || String(location.pathname || '');
          } catch (e) { return String(location.pathname || ''); }
        };

        function report(kind, v) {
          var payload = {
            event: 'playbackDiag',
            kind: kind,
            readyState: Number(v.readyState || 0),
            networkState: Number(v.networkState || 0)
          };
          try {
            var handlers = window.webkit && window.webkit.messageHandlers;
            var handler = handlers && (handlers.pineYTWeb || handlers.pineYT);
            if (handler) handler.postMessage(payload);
          } catch (e) {}
        }

        function stop() {
          if (timer) clearInterval(timer);
          timer = null;
          video = null;
        }

        function resetBaseline(v, now) {
          lastTime = Number(v.currentTime || 0);
          lastProgressAt = now;
        }

        function recoverOnce(v) {
          // Nếu kẹt đúng lúc có quảng cáo thì ngừng bỏ qua quảng cáo cho riêng video này.
          if (document.querySelector('.html5-video-player.ad-showing, .html5-video-player.ad-interrupting')) {
            window.__pineAdBypassKey = window.__pineVideoKey();
          }
          var t = Number(v.currentTime || 0);
          var target = null;
          for (var i = 0; i < v.buffered.length; i++) {
            var start = v.buffered.start(i);
            if (start > t && start - t <= 1) { target = start + 0.02; break; }
          }
          if (target === null && v.readyState >= 3) target = t + 0.05;
          if (target !== null && (!isFinite(v.duration) || target < v.duration)) v.currentTime = target;
          var p = v.play();
          if (p && p.catch) p.catch(function () {});
        }

        function tick() {
          try {
            var v = video;
            if (!v || !v.isConnected || v.paused || v.ended) { stop(); return; }
            var now = Date.now();
            var gap = now - lastTickAt;
            lastTickAt = now;
            // Hệ thống tạm ngưng trang, mất mạng hoặc đang tua: không tính là đứng hình.
            if (gap > 2000 || navigator.onLine === false || v.seeking) { resetBaseline(v, now); return; }
            if (Math.abs(Number(v.currentTime || 0) - lastTime) > 0.01) { resetBaseline(v, now); return; }
            if (now - lastProgressAt < STALL_LIMIT) return;

            var key = window.__pineVideoKey();
            if (v.readyState < 1) {
              if (reportedKey !== key) { reportedKey = key; report('waitingMetadata', v); }
              return;
            }
            if (recoveredKey === key) {
              if (reportedKey !== key + ':after') { reportedKey = key + ':after'; report('stillStalled', v); }
              return;
            }
            recoveredKey = key;
            report('stalled', v);
            resetBaseline(v, now);
            recoverOnce(v);
          } catch (e) { stop(); }
        }

        document.addEventListener('play', function (evt) {
          var v = evt && evt.target;
          if (!v || v.tagName !== 'VIDEO') return;
          video = v;
          lastTickAt = Date.now();
          resetBaseline(v, lastTickAt);
          if (!timer) timer = setInterval(tick, TICK);
        }, true);
      } catch (e) {}
    })();
    """

    // Chạy sau khi trang dựng xong: đánh dấu nhãn quảng cáo trả phí, không bao giờ đụng tới video.
    static let feedCleanupJS = """
    (function () {
      try {
        if (window.__pineRunFeedCleanup) return;
        var ATTR = 'data-pine-paid-label';
        var phrases = [
          'chứa nội dung được trả tiền để quảng cáo',
          'includes paid promotion'
        ];
        var queue = [];
        var timer = null;

        function enabled() {
          return !!(window.__pineOptions && window.__pineOptions.hidePaidPromotion);
        }
        function matches(text) {
          var t = String(text || '').split(/\\s+/).join(' ').trim().toLowerCase();
          return phrases.indexOf(t) !== -1;
        }
        function isSafe(el) {
          return el && el.tagName !== 'VIDEO' && el !== document.body && !el.querySelector('video, iframe');
        }
        function scan(root) {
          if (!root || !root.isConnected) return;
          var walker = document.createTreeWalker(root, 4);
          var node = root.nodeType === 3 ? root : walker.nextNode();
          while (node) {
            var len = node.nodeValue ? node.nodeValue.length : 0;
            if (len > 10 && len < 120 && matches(node.nodeValue)) {
              var el = node.parentElement;
              var box = el && el.closest('a, button');
              if (!box || !matches(box.textContent)) box = el;
              if (isSafe(box)) box.setAttribute(ATTR, '');
            }
            node = walker.nextNode();
          }
        }
        function flush() {
          timer = null;
          if (!enabled()) { queue = []; return; }
          // YouTube tái sử dụng phần tử: bỏ dấu nếu chữ bên trong đã đổi.
          var marked = document.querySelectorAll('[' + ATTR + ']');
          for (var m = 0; m < marked.length; m++) {
            if (!matches(marked[m].textContent)) marked[m].removeAttribute(ATTR);
          }
          var batch = queue.splice(0, 80);
          for (var i = 0; i < batch.length; i++) scan(batch[i]);
          if (queue.length) timer = setTimeout(flush, 200);
        }
        window.__pineRunFeedCleanup = function () {
          if (!enabled() || !document.body) return;
          queue.push(document.body);
          if (!timer) timer = setTimeout(flush, 0);
        };

        new MutationObserver(function (mutations) {
          if (!enabled()) return;
          for (var i = 0; i < mutations.length; i++) {
            var added = mutations[i].addedNodes;
            for (var j = 0; j < added.length; j++) {
              if (added[j].nodeType === 1 || added[j].nodeType === 3) queue.push(added[j]);
            }
          }
          if (queue.length && !timer) timer = setTimeout(flush, 200);
        }).observe(document.documentElement, { childList: true, subtree: true });

        window.__pineRunFeedCleanup();
      } catch (e) {}
    })();
    """

    // Shared WKContentRuleList JSON blocking dedicated YouTube ad and telemetry hosts
    // without interfering with accounts.google.com, youtube.com playback, googlevideo.com, or ytimg.com.
    static let adBlockContentRulesJSON = """
    [
      {
        "trigger": { "url-filter": ".*doubleclick\\\\.net.*" },
        "action": { "type": "block" }
      },
      {
        "trigger": { "url-filter": ".*googlesyndication\\\\.com.*" },
        "action": { "type": "block" }
      },
      {
        "trigger": { "url-filter": ".*googleadservices\\\\.com.*" },
        "action": { "type": "block" }
      },
      {
        "trigger": { "url-filter": ".*youtube\\\\.com/api/stats/ads.*" },
        "action": { "type": "block" }
      },
      {
        "trigger": { "url-filter": ".*youtube\\\\.com/pagead/.*" },
        "action": { "type": "block" }
      },
      {
        "trigger": { "url-filter": ".*youtube\\\\.com/ptracking.*" },
        "action": { "type": "block" }
      }
    ]
    """

    // Shared atDocumentStart script keeping media active when app switches to background or screen locks.
    static let backgroundAudioUnblockJS = """
    (function () {
      try {
        if (window.__pineBgUnblockInstalled) return;
        window.__pineBgUnblockInstalled = true;

        var defineFalse = function (obj, prop) {
          try { Object.defineProperty(obj, prop, { get: function () { return false; }, configurable: true }); } catch (e) {}
        };
        var defineVisible = function (obj, prop) {
          try { Object.defineProperty(obj, prop, { get: function () { return 'visible'; }, configurable: true }); } catch (e) {}
        };
        defineFalse(document, 'hidden');
        defineFalse(document, 'webkitHidden');
        defineVisible(document, 'visibilityState');
        defineVisible(document, 'webkitVisibilityState');
        if (typeof Document !== 'undefined' && Document.prototype) {
          defineFalse(Document.prototype, 'hidden');
          defineFalse(Document.prototype, 'webkitHidden');
          defineVisible(Document.prototype, 'visibilityState');
          defineVisible(Document.prototype, 'webkitVisibilityState');
        }
        var blocked = { visibilitychange: true, webkitvisibilitychange: true, pagehide: true, blur: true };
        var origWinAdd = window.__pineOrigWinAddEventListener || window.addEventListener;
        var origDocAdd = window.__pineOrigDocAddEventListener || document.addEventListener;
        window.__pineOrigWinAddEventListener = origWinAdd;
        window.__pineOrigDocAddEventListener = origDocAdd;

        window.addEventListener = function (type, listener, options) {
          if (blocked[String(type || '').toLowerCase()]) return;
          return origWinAdd.apply(this, arguments);
        };
        document.addEventListener = function (type, listener, options) {
          if (blocked[String(type || '').toLowerCase()]) return;
          return origDocAdd.apply(this, arguments);
        };
        ['visibilitychange', 'webkitvisibilitychange', 'pagehide', 'blur'].forEach(function (name) {
          try {
            origWinAdd.call(window, name, function (evt) {
              if (evt && evt.stopImmediatePropagation) evt.stopImmediatePropagation();
            }, true);
            origDocAdd.call(document, name, function (evt) {
              if (evt && evt.stopImmediatePropagation) evt.stopImmediatePropagation();
            }, true);
          } catch (err) {}
        });
      } catch (e) {}
    })();
    """
}
