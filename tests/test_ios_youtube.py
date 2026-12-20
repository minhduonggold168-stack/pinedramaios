"""Kiểm tra tĩnh cho phần YouTube trên iOS (chạy được trên Windows, không cần Xcode)."""

from __future__ import annotations

import json
import plistlib
import re
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
APP_DIR = REPO_ROOT / "ios" / "PineShield"


def read(name: str) -> str:
    return (APP_DIR / name).read_text(encoding="utf-8")


def swift_block(source: str, name: str) -> str:
    """Lấy nội dung chuỗi nhiều dòng của Swift và bỏ lớp thoát ký tự."""
    match = re.search(r"static let " + name + r' = """\n(.*?)\n    """', source, re.DOTALL)
    assert match, f"Không tìm thấy {name}"
    return match.group(1).replace("\\\\", "\\")


class IOSYouTubeTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.shared = read("YouTubeSharedWebScripts.swift")
        cls.web = read("YouTubeWebBrowserView.swift")
        cls.embed = read("YouTubeEmbedPlayerView.swift")

    def test_rules_never_block_media_domains(self) -> None:
        rules = json.loads(swift_block(self.shared, "adBlockContentRulesJSON"))
        patterns = [r["trigger"]["url-filter"] for r in rules if r["action"]["type"] == "block"]
        self.assertTrue(patterns)
        must_load = [
            "https://rr3---sn-8pxuuxa.googlevideo.com/videoplayback?id=1&itag=18",
            "https://youtubei.googleapis.com/youtubei/v1/player",
            "https://m.youtube.com/youtubei/v1/player?prettyPrint=false",
            "https://m.youtube.com/watch?v=abc",
            "https://i.ytimg.com/vi/abc/hqdefault.jpg",
            "https://v16.tiktokcdn.com/video.mp4",
            "https://v16.byteoversea.com/video.mp4",
            "https://v16.muscdn.com/video.mp4",
        ]
        for url in must_load:
            for pattern in patterns:
                self.assertIsNone(re.search(pattern, url), msg=f"{pattern} chặn nhầm {url}")
        ad = "https://googleads.g.doubleclick.net/pagead/id"
        self.assertTrue(any(re.search(p, ad) for p in patterns))

    def test_rule_list_is_cached_by_content_hash(self) -> None:
        self.assertIn("SHA256.hash(data: Data(adBlockContentRulesJSON.utf8))", self.shared)
        self.assertLess(
            self.shared.index("store.lookUpContentRuleList("),
            self.shared.index("store.compileContentRuleList("),
        )
        for source in (self.web, self.embed):
            self.assertIn("YouTubeSharedWebScripts.loadAdBlockRuleList", source)
            self.assertNotIn("compileContentRuleList", source)

    def test_css_never_hides_video_or_player(self) -> None:
        css = swift_block(self.web, "coreStartCSSScript")
        selectors = re.findall(r"'([^']*)'", css)
        for line in selectors:
            for part in re.split(r"[,{]", line):
                last = part.strip().split(" ")[-1]
                self.assertNotIn(last, {"video", ".html5-video-player", "#player", "ytm-player"})
        self.assertNotRegex(css + self.shared, r"#000000")
        self.assertIn("!el.querySelector('video, iframe')", self.shared)

    def test_watchdog_recovers_once_without_reload(self) -> None:
        js = swift_block(self.shared, "playbackWatchdogJS")
        self.assertIn("STALL_LIMIT = 2500", js)
        self.assertIn("if (recoveredKey === key)", js)
        self.assertNotIn("reload", js)
        self.assertIn("guard ctrl.webContentRetryTimestamps.isEmpty else", self.web)

    def test_playback_configuration_and_dark_background(self) -> None:
        for source in (self.web, self.embed):
            self.assertIn("config.allowsInlineMediaPlayback = true", source)
            self.assertIn("config.mediaTypesRequiringUserActionForPlayback = []", source)
        self.assertIn("background: #0F0F0F !important", self.web)
        color = json.loads(read("Assets.xcassets/LaunchBackground.colorset/Contents.json"))
        comps = color["colors"][0]["color"]["components"]
        self.assertEqual([comps[c] for c in ("red", "green", "blue")], ["0x0F"] * 3)
        for rel in ("PineShield/Info.plist", "PinePlayLite/Info.plist"):
            info = plistlib.loads((REPO_ROOT / "ios" / rel).read_bytes())
            self.assertEqual(info["UILaunchScreen"]["UIColorName"], "LaunchBackground")

    def test_home_uses_history_and_toggles_exist(self) -> None:
        self.assertIn("webView.go(to: item)", self.web)
        for label in ("Ẩn mục Chơi game", "Ẩn nhãn quảng cáo trả phí", "Tự bỏ qua quảng cáo lọt lưới"):
            self.assertIn(label, self.web)

    def test_no_deprecated_key_window_and_logger_off_by_default(self) -> None:
        for path in (REPO_ROOT / "ios").rglob("*.swift"):
            self.assertNotIn(".keyWindow", path.read_text(encoding="utf-8"), msg=path.name)
        self.assertIn("diagnosticsEnabled = false", read("UnifiedSettingsView.swift"))
        self.assertIn("guard isEnabled else { return }", read("DiagnosticLogger.swift"))

    def test_logger_redaction_patterns(self) -> None:
        source = read("DiagnosticLogger.swift")
        rules = re.findall(r'\(#"(.*?)"#, "(.*?)"\)', source)
        self.assertEqual(len(rules), 3)
        text = "https://m.youtube.com/watch?v=abc&t=1 token=xyz123 Authorization: Bearer qwe a.b@mail.com"
        for pattern, replacement in rules:
            text = re.sub(pattern, replacement.replace("$1", r"\1"), text)
        for secret in ("v=abc", "xyz123", "qwe", "a.b@mail.com"):
            self.assertNotIn(secret, text)


if __name__ == "__main__":
    unittest.main()
