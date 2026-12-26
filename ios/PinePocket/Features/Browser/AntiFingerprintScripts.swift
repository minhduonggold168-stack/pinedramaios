import Foundation

/// Hardened anti-fingerprinting & privacy script injected when High Privacy / Air-Gapped
/// is active (or toggled manually per tab). Never breaks standard reading layouts.
enum AntiFingerprintScripts {
    static let hardeningJS = """
    (function () {
      try {
        if (window.__pinePocketAntiFPInstalled) return;
        window.__pinePocketAntiFPInstalled = true;

        // Normalize hardware hints to common baseline values.
        try {
          Object.defineProperty(navigator, 'hardwareConcurrency', { get: function () { return 4; }, configurable: true });
        } catch (e) {}
        try {
          Object.defineProperty(navigator, 'deviceMemory', { get: function () { return 4; }, configurable: true });
        } catch (e) {}
        try {
          Object.defineProperty(navigator, 'doNotTrack', { get: function () { return '1'; }, configurable: true });
        } catch (e) {}

        // Block navigator.sendBeacon tracking exfiltration.
        if (navigator && typeof navigator.sendBeacon === 'function') {
          navigator.sendBeacon = function () { return false; };
        }

        // Block silent automated clipboard reads.
        if (navigator && navigator.clipboard && typeof navigator.clipboard.readText === 'function') {
          navigator.clipboard.readText = function () {
            return Promise.reject(new DOMException('Clipboard read blocked by PinePocket OPSEC', 'NotAllowedError'));
          };
        }

        // Slight deterministic jitter on Canvas readout to blunt cross-site canvas fingerprints.
        var origGetImageData = CanvasRenderingContext2D && CanvasRenderingContext2D.prototype.getImageData;
        if (origGetImageData) {
          CanvasRenderingContext2D.prototype.getImageData = function () {
            var data = origGetImageData.apply(this, arguments);
            if (data && data.data && data.data.length >= 4) {
              data.data[0] = (data.data[0] ^ 1) & 255;
            }
            return data;
          };
        }

        var origToDataURL = HTMLCanvasElement && HTMLCanvasElement.prototype.toDataURL;
        if (origToDataURL) {
          HTMLCanvasElement.prototype.toDataURL = function () {
            try {
              var ctx = this.getContext && this.getContext('2d');
              if (ctx && this.width > 0 && this.height > 0) {
                var px = ctx.getImageData(0, 0, 1, 1);
                px.data[3] = Math.max(0, Math.min(255, px.data[3] ^ 1));
                ctx.putImageData(px, 0, 0);
              }
            } catch (e) {}
            return origToDataURL.apply(this, arguments);
          };
        }

        // Mask WebGL vendor/renderer strings.
        var patchWebGL = function (proto) {
          if (!proto || !proto.getParameter) return;
          var orig = proto.getParameter;
          proto.getParameter = function (param) {
            if (param === 37445) return 'Apple Inc.';
            if (param === 37446) return 'Apple GPU';
            return orig.apply(this, arguments);
          };
        };
        if (typeof WebGLRenderingContext !== 'undefined') patchWebGL(WebGLRenderingContext.prototype);
        if (typeof WebGL2RenderingContext !== 'undefined') patchWebGL(WebGL2RenderingContext.prototype);

        // Mild jitter on AudioBuffer readout.
        if (typeof AudioBuffer !== 'undefined' && AudioBuffer.prototype.getChannelData) {
          var origAudio = AudioBuffer.prototype.getChannelData;
          AudioBuffer.prototype.getChannelData = function () {
            var buf = origAudio.apply(this, arguments);
            if (buf && buf.length > 0) {
              buf[0] = buf[0] + 1e-7;
            }
            return buf;
          };
        }
      } catch (e) {}
    })();
    """

    static let extractReadableTextJS = """
    (function () {
      try {
        var root = document.querySelector('article') || document.querySelector('main') || document.body;
        if (!root) return '';
        var clone = root.cloneNode(true);
        var removeSel = 'script, style, noscript, template, svg, iframe, [hidden], [aria-hidden="true"]';
        var nodes = clone.querySelectorAll(removeSel);
        for (var i = 0; i < nodes.length; i++) {
          nodes[i].remove();
        }
        return (clone.innerText || clone.textContent || '').trim();
      } catch (e) {
        return '';
      }
    })();
    """
}
