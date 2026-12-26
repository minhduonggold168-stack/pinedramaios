"""Static checks for PinePocket v2 iOS app, Rust core hygiene, and GitHub Actions IPA workflow."""

from __future__ import annotations

import json
import plistlib
import re
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
CRATE_DIR = REPO_ROOT / "crates" / "pinepocket-core"
IOS_DIR = REPO_ROOT / "ios" / "PinePocket"
WORKFLOW_PATH = REPO_ROOT / ".github" / "workflows" / "ios-pinepocket-v2.yml"


def all_text(root: Path, suffixes: tuple[str, ...]) -> dict[Path, str]:
    files: dict[Path, str] = {}
    for path in sorted(root.rglob("*")):
        if "target" in path.parts or "Vendor" in path.parts:
            continue
        if path.is_file() and path.suffix in suffixes:
            files[path] = path.read_text(encoding="utf-8")
    return files


class PinePocketV2Tests(unittest.TestCase):
    def test_info_plist_permissions_ats_and_zero_telemetry(self) -> None:
        pl_path = IOS_DIR / "Info.plist"
        self.assertTrue(pl_path.is_file(), "Missing ios/PinePocket/Info.plist")
        pl = plistlib.loads(pl_path.read_bytes())

        self.assertEqual(pl.get("CFBundleDisplayName"), "PinePocket")
        self.assertTrue(pl.get("UIFileSharingEnabled"))
        self.assertTrue(pl.get("LSSupportsOpeningDocumentsInPlace"))
        for key in (
            "NSFaceIDUsageDescription",
            "NSPhotoLibraryUsageDescription",
            "NSPhotoLibraryAddUsageDescription",
            "NSLocalNetworkUsageDescription",
            "UILaunchScreen",
            "UIApplicationSceneManifest",
        ):
            self.assertIn(key, pl, f"Missing Info.plist key: {key}")

        ats = pl.get("NSAppTransportSecurity", {})
        self.assertIs(ats.get("NSAllowsArbitraryLoads"), False)
        self.assertIs(ats.get("NSAllowsLocalNetworking"), True)
        self.assertIs(ats.get("NSAllowsArbitraryLoadsInWebContent"), True)

        # Zero cloud OAuth / Gmail / telemetry schemes on single-user PinePocket v2.
        self.assertNotIn("LSApplicationQueriesSchemes", pl)
        self.assertNotIn("CFBundleURLTypes", pl)

    def test_rust_core_has_zero_unwrap_or_expect_in_src(self) -> None:
        src_files = all_text(CRATE_DIR / "src", (".rs",))
        self.assertGreaterEqual(len(src_files), 12)
        hits: list[str] = []
        for path, text in src_files.items():
            for line_no, line in enumerate(text.splitlines(), 1):
                if ".unwrap(" in line or ".expect(" in line:
                    hits.append(f"{path.relative_to(REPO_ROOT)}:{line_no}: {line.strip()}")
        self.assertEqual(hits, [], f"unwrap/expect found in crates/pinepocket-core/src:\n" + "\n".join(hits))

    def test_guard_policy_copied_intact(self) -> None:
        policy_path = CRATE_DIR / "resources" / "pinepocket_guard_policy.json"
        self.assertTrue(policy_path.is_file())
        data = json.loads(policy_path.read_text(encoding="utf-8"))
        self.assertIn("authorized_scope=false", data["always_block_substrings"])
        self.assertIn("sandbox=host_os", data["always_block_substrings"])
        self.assertIn("sandbox=none", data["always_block_substrings"])
        self.assertEqual(data["ios_opsec_defaults"]["default_threat_profile"], "high_privacy")
        self.assertEqual(data["ios_opsec_defaults"]["max_self_heal_retries"], 2)

    def test_zero_secrets_across_pinepocket_v2(self) -> None:
        secret_patterns = [
            re.compile(r"\b(?:sk-[A-Za-z0-9]{20,}|ghp_[A-Za-z0-9]{20,}|AIza[A-Za-z0-9_\-]{30,})\b"),
            re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----"),
            re.compile(r"(?i)(?:api_key|hf_token|client_secret)\s*=\s*['\"][A-Za-z0-9_\-]{16,}['\"]"),
        ]
        files = {
            **all_text(CRATE_DIR / "src", (".rs",)),
            **all_text(CRATE_DIR / "include", (".h", ".modulemap")),
            **all_text(IOS_DIR, (".swift", ".h", ".mm", ".yml", ".plist")),
        }
        hits: list[str] = []
        for path, text in files.items():
            for pat in secret_patterns:
                for m in pat.finditer(text):
                    hits.append(f"{path.relative_to(REPO_ROOT)}: {m.group(0)[:24]}...")
        self.assertEqual(hits, [], "Possible secret leaks:\n" + "\n".join(hits))

    def test_ios_required_features_and_hig_cleanliness(self) -> None:
        swift_files = all_text(IOS_DIR, (".swift", ".mm", ".h"))
        combined = "\n".join(swift_files.values())

        # Mandatory architecture & security primitives
        for token in (
            "WKWebsiteDataStore(forIdentifier:",
            "WKWebsiteDataStore.nonPersistent()",
            "proxyConfigurations",
            "allowsContentJavaScript",
            "isExcludedFromBackup",
            "kSecAttrAccessibleWhenUnlockedThisDeviceOnly",
            "didReceiveMemoryWarningNotification",
            "ILLUSTRATION — NOT ACTUAL FOOTAGE",
            "voxel_day",
            "voxel_dramatic_dusk",
            "bodycam_diagram_navy",
            "noir_clay",
            "studio_clean",
            "<untrusted_tool_output source=\\\"browser\\\">",
            "Documents/Import_Models",
            "pinepocket-v2-gemma3-1b-q4_k_m.gguf",
            "monospacedDigit",
        ):
            self.assertIn(token, combined, f"Missing required iOS feature token: {token}")

        # Private iOS API ban + minimalist anti-AI-slop UI check
        for forbidden in (
            "LSApplicationWorkspace",
            "privateFrameworks",
            "_CTServerConnection",
            "SBSCopyFrontmostApplicationDisplayIdentifier",
            "✨",
        ):
            self.assertNotIn(forbidden, combined, f"Forbidden token found in iOS sources: {forbidden}")

        # Ensure zero telemetry / cloud login URLs from legacy PineShield
        for legacy in ("pineplay-bridge", "workers.dev", "googlegmail", "googleapis.com"):
            self.assertNotIn(legacy, combined, f"Legacy cloud endpoint leaked into PinePocket v2: {legacy}")

    def test_project_yml_and_github_workflow_produce_unsigned_ipa(self) -> None:
        yml = (IOS_DIR / "project.yml").read_text(encoding="utf-8")
        self.assertIn("com.pinepocket.app", yml)
        self.assertIn("-lpinepocket_core", yml)
        self.assertIn("-lllama_ios", yml)
        self.assertIn("CODE_SIGNING_ALLOWED: NO", yml)

        wf = WORKFLOW_PATH.read_text(encoding="utf-8")
        self.assertIn("aarch64-apple-ios", wf)
        self.assertIn("GGML_METAL=ON", wf)
        self.assertIn("PinePocket-v2-unsigned.ipa", wf)
        self.assertIn("cargo test --manifest-path crates/pinepocket-core/Cargo.toml", wf)
        self.assertNotIn("altool", wf)


if __name__ == "__main__":
    unittest.main()
