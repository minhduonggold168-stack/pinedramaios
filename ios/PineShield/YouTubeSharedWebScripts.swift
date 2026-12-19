import Foundation

enum YouTubeSharedWebScripts {
    static let adBlockRuleIdentifier = "PinePlayYouTubeAdRules"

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
