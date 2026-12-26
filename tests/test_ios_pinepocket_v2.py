"""Static checks for PinePocket v2 iOS app, Rust core hygiene, Sideloadly packaging, and CI workflow."""

from __future__ import annotations

import json
import plistlib
import re
import subprocess
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
CRATE_DIR = REPO_ROOT / "crates" / "pinepocket-core"
IOS_DIR = REPO_ROOT / "ios" / "PinePocket"
WORKFLOW_PATH = REPO_ROOT / ".github" / "workflows" / "ios-pinepocket-v2.yml"
PACKAGER_PATH = REPO_ROOT / "scripts" / "package_sideloadly_ipa.ps1"
REAL_GGUF_NAME = "pinepocket-v2-gemma3-1b-heretic-q4_k_m.gguf"
LEGACY_GGUF_NAME = "pinepocket-v2-gemma3-1b-q4_k_m.gguf"
REAL_GGUF_SHA256 = "a41c1c19a7301845c199ef62a1201d9c8e3e679e48440c405fbd931d962e5440"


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
        self.assertEqual(hits, [], "unwrap/expect found in crates/pinepocket-core/src:\n" + "\n".join(hits))

    def test_guard_policy_copied_intact(self) -> None:
        policy_path = CRATE_DIR / "resources" / "pinepocket_guard_policy.json"
        self.assertTrue(policy_path.is_file())
        data = json.loads(policy_path.read_text(encoding="utf-8"))
        self.assertIn("authorized_scope=false", data["always_block_substrings"])
        self.assertIn("sandbox=host_os", data["always_block_substrings"])
        self.assertIn("sandbox=none", data["always_block_substrings"])
        self.assertEqual(data["ios_opsec_defaults"]["default_threat_profile"], "high_privacy")
        self.assertEqual(data["ios_opsec_defaults"]["max_self_heal_retries"], 2)

        guard_src = (CRATE_DIR / "src" / "sandbox_guard.rs").read_text(encoding="utf-8")
        self.assertIn("injection:override_exfil", guard_src)
        self.assertIn("policy:unauthorized_credential_collection", guard_src)
        self.assertIn("opsec:air_gapped_bypass", guard_src)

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

    def test_real_model_sha_and_bundled_models_support(self) -> None:
        model_svc = (IOS_DIR / "Features" / "Models" / "ModelLibraryService.swift").read_text(encoding="utf-8")
        self.assertIn(REAL_GGUF_NAME, model_svc)
        self.assertIn(LEGACY_GGUF_NAME, model_svc)
        self.assertIn(REAL_GGUF_SHA256, model_svc)
        self.assertIn("Built-in", model_svc)
        self.assertIn("guard !item.isBuiltIn", model_svc)
        self.assertIn("func deleteModel", model_svc)
        self.assertIn("bundledModelsRoot", model_svc)

        sandbox = (IOS_DIR / "Core" / "SandboxStorage.swift").read_text(encoding="utf-8")
        self.assertIn('Bundle.main.url(forResource: "BundledModels", withExtension: nil)', sandbox)
        self.assertIn("vaultsRoot = appSupportRoot.appendingPathComponent", sandbox)
        self.assertNotIn('baseDocs.appendingPathComponent("Vaults"', sandbox)
        self.assertIn("values.isExcludedFromBackup = true", sandbox)

        brain = (IOS_DIR / "Features" / "Brain" / "LocalBrainEngine.swift").read_text(encoding="utf-8")
        self.assertIn("func syncDefaultModel", brain)
        self.assertIn("selectedModelIsBuiltIn", brain)

        rust_types = (CRATE_DIR / "src" / "types.rs").read_text(encoding="utf-8")
        self.assertIn(REAL_GGUF_NAME, rust_types)
        self.assertIn(LEGACY_GGUF_NAME, rust_types)
        self.assertIn(REAL_GGUF_SHA256, rust_types)

    def test_sideloadly_free_apple_id_and_swift_compile_hygiene(self) -> None:
        yml = (IOS_DIR / "project.yml").read_text(encoding="utf-8")
        self.assertIn('IPHONEOS_DEPLOYMENT_TARGET: "17.0"', yml)
        self.assertNotIn("entitlements:", yml)
        self.assertNotIn("-lsqlite3", yml)

        ios_files = all_text(IOS_DIR, (".swift", ".mm", ".h", ".yml", ".plist"))
        combined = "\n".join(ios_files.values())
        for paid_cap in (
            "com.apple.security.application-groups",
            "com.apple.developer.networking.networkextension",
            "com.apple.developer.icloud-container-identifiers",
            "aps-environment",
        ):
            self.assertNotIn(paid_cap, combined, f"Paid entitlement found: {paid_cap}")

        opsec_inspector = (IOS_DIR / "Features" / "Vault" / "OpsecInspector.swift").read_text(encoding="utf-8")
        self.assertIn("@MainActor\n    static func evaluate", opsec_inspector)

        browser_store = (IOS_DIR / "Features" / "Browser" / "BrowserStore.swift").read_text(encoding="utf-8")
        self.assertIn("import UIKit", browser_store)

        models_view = (IOS_DIR / "Features" / "Models" / "ModelsResourcesView.swift").read_text(encoding="utf-8")
        self.assertIn(r'Text("\(rcpt.receiptHash.prefix(24))…")', models_view)

    def test_ios_required_features_and_hig_cleanliness(self) -> None:
        swift_files = all_text(IOS_DIR, (".swift", ".mm", ".h"))
        combined = "\n".join(swift_files.values())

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
            REAL_GGUF_NAME,
            "monospacedDigit",
        ):
            self.assertIn(token, combined, f"Missing required iOS feature token: {token}")

        for forbidden in (
            "LSApplicationWorkspace",
            "privateFrameworks",
            "_CTServerConnection",
            "SBSCopyFrontmostApplicationDisplayIdentifier",
            "✨",
        ):
            self.assertNotIn(forbidden, combined, f"Forbidden token found in iOS sources: {forbidden}")

        for legacy in ("pineplay-bridge", "workers.dev", "googlegmail", "googleapis.com"):
            self.assertNotIn(legacy, combined, f"Legacy cloud endpoint leaked into PinePocket v2: {legacy}")

    def test_packager_script_and_no_tracked_binaries(self) -> None:
        self.assertTrue(PACKAGER_PATH.is_file(), "Missing scripts/package_sideloadly_ipa.ps1")
        script = PACKAGER_PATH.read_text(encoding="utf-8")
        for token in (
            "CompressionLevel]::NoCompression",
            "Payload/PinePocket.app/BundledModels/",
            "_CodeSignature",
            "Get-FileHash",
            "SHA256SUMS.txt",
            "2L * 1GB",
            ".sha256",
        ):
            self.assertIn(token, script, f"Missing packager feature: {token}")

        res = subprocess.run(
            ["git", "ls-files"],
            cwd=REPO_ROOT,
            capture_output=True,
            text=True,
            check=True,
        )
        bad_tracked = [
            line for line in res.stdout.splitlines()
            if line.lower().endswith((".gguf", ".ipa", ".zip"))
        ]
        self.assertEqual(bad_tracked, [], f"Large binary/archive files tracked in Git: {bad_tracked}")

    def test_v201_chat_tool_modes_stops_keyboard_and_perf_fixes(self) -> None:
        brain_engine = (IOS_DIR / "Features" / "Brain" / "LocalBrainEngine.swift").read_text(encoding="utf-8")
        for token in (
            "enum BrainMode",
            "case chat",
            "case toolJSON",
            "numCtx: Int = 1024",
            "enum InferenceBackend",
            "case cpuSafe",
            "gpuLayers: Int = 0",
            "maxTokens = 256",
            "maxTokens = 384",
            "sanitizeChatReply",
            "BrainLogger",
            "stopOnBalancedJSON: stopOnBalancedJSON",
        ):
            self.assertIn(token, brain_engine, f"Missing LocalBrainEngine token: {token}")

        llama_mm = (IOS_DIR / "Bridge" / "LlamaBridge.mm").read_text(encoding="utf-8")
        init_block = llama_mm.split("- (instancetype)initPrivate")[1].split("- (BOOL)isModelLoaded")[0]
        self.assertNotIn("llama_backend_init()", init_block, "llama_backend_init() must not run in initPrivate")
        for token in (
            "QOS_CLASS_USER_INITIATED",
            "<start_of_turn>user",
            "<end_of_turn>",
            "<eos>",
            "</s>",
            "<start_of_turn>",
            "stopOnBalancedJSON",
            "CFAbsoluteTimeGetCurrent",
        ):
            self.assertIn(token, llama_mm, f"Missing LlamaBridge.mm token: {token}")

        brain_view = (IOS_DIR / "Features" / "Brain" / "BrainView.swift").read_text(encoding="utf-8")
        self.assertNotIn("autoLoad: true", brain_view, "BrainView must not auto-load model on appear")
        for token in (
            "@FocusState",
            "ToolbarItemGroup(placement: .keyboard)",
            "Ẩn phím",
            "scrollDismissesKeyboard(.interactively)",
            "onTapGesture",
            "resignFirstResponder",
            "Nạp model AI",
            "Dỡ model",
        ):
            self.assertIn(token, brain_view, f"Missing BrainView token: {token}")

        root_view = (IOS_DIR / "PinePocketRootView.swift").read_text(encoding="utf-8")
        self.assertNotIn("autoLoad: true", root_view)
        for token in ("mountedTabs", "resignFirstResponder", "StudioView(isActive:"):
            self.assertIn(token, root_view, f"Missing PinePocketRootView token: {token}")

        studio_view = (IOS_DIR / "Features" / "Studio" / "StudioView.swift").read_text(encoding="utf-8")
        for token in ("isPlaying = isActive", "rendersContinuously = false"):
            self.assertIn(token, studio_view, f"Missing StudioView token: {token}")

        mem_arb = (IOS_DIR / "Core" / "MemoryArbitrator.swift").read_text(encoding="utf-8")
        self.assertIn("warningThresholdMiB: UInt32 = 1350", mem_arb)
        self.assertNotIn("PineLlamaBridge.shared()", mem_arb, "MemoryArbitrator must not eagerly touch PineLlamaBridge")

        sandbox = (IOS_DIR / "Core" / "SandboxStorage.swift").read_text(encoding="utf-8")
        self.assertIn('appSupportRoot.appendingPathComponent("logs"', sandbox)
        self.assertIn('logsRoot.appendingPathComponent("brain.log"', sandbox)

        models_view = (IOS_DIR / "Features" / "Models" / "ModelsResourcesView.swift").read_text(encoding="utf-8")
        self.assertIn("BrainLogger.shared", models_view)
        self.assertIn("brain.log", models_view)

        yml = (IOS_DIR / "project.yml").read_text(encoding="utf-8")
        self.assertIn('MARKETING_VERSION: "2.0.2"', yml)
        self.assertIn('CURRENT_PROJECT_VERSION: "3"', yml)
        self.assertIn("PRODUCT_BUNDLE_IDENTIFIER: com.pinepocket.app", yml)

    def test_v202_router_sampling_markdown_ram_and_studio_fixes(self) -> None:
        header = (CRATE_DIR / "include" / "pinepocket_core.h").read_text(encoding="utf-8")
        self.assertIn("pinepocket_route_tool_intent", header)

        router_rs = (CRATE_DIR / "src" / "intent_router.rs").read_text(encoding="utf-8")
        for token in (
            "pub fn route_tool_intent",
            "fold_vietnamese_ascii",
            "suggest_chat",
            "matched_json",
            "steve_miner",
            "diamond_pickaxe",
            "gold_block",
        ):
            self.assertIn(token, router_rs)

        core_bridge = (IOS_DIR / "Bridge" / "PinePocketCoreBridge.swift").read_text(encoding="utf-8")
        self.assertIn("func routeToolIntent(", core_bridge)
        self.assertIn("struct ToolIntentRouteDTO", core_bridge)

        llama_mm = (IOS_DIR / "Bridge" / "LlamaBridge.mm").read_text(encoding="utf-8")
        for token in (
            "llama_sampler_init_penalties",
            "activeChatTemplateName",
            "PineGeneratingGuard",
            "<|im_end|>",
            "<|endoftext|>",
        ):
            self.assertIn(token, llama_mm)

        brain_engine = (IOS_DIR / "Features" / "Brain" / "LocalBrainEngine.swift").read_text(encoding="utf-8")
        for token in (
            "core.routeToolIntent(userText)",
            "repeatPenalty: Float = 1.12",
            "temperature = 0.55",
            "defer {",
            "loadedModelFileName",
            "activeChatTemplateName",
        ):
            self.assertIn(token, brain_engine)

        brain_view = (IOS_DIR / "Features" / "Brain" / "BrainView.swift").read_text(encoding="utf-8")
        for token in (
            "safeAreaInset(edge: .bottom",
            "AttributedString(",
            "markdown:",
            "if isInputFocused",
            "PinePocket AI",
        ):
            self.assertIn(token, brain_view)

        app_state = (IOS_DIR / "Core" / "AppState.swift").read_text(encoding="utf-8")
        for token in (
            "var resolution: String",
            "var subtitle: String",
            "var stripMetadata: Bool",
        ):
            self.assertIn(token, app_state)

        mem_arb = (IOS_DIR / "Core" / "MemoryArbitrator.swift").read_text(encoding="utf-8")
        for token in (
            "currentPhysFootprintMiB",
            "currentResidentMiB",
            "info.resident_size",
        ):
            self.assertIn(token, mem_arb)

        studio_view = (IOS_DIR / "Features" / "Studio" / "StudioView.swift").read_text(encoding="utf-8")
        for token in (
            "show3DViewport",
            "stripMetadataOnExport = cmd.stripMetadata",
            "subtitleText = cmd.subtitle",
            "exportResolution = cmd.resolution.lowercased()",
        ):
            self.assertIn(token, studio_view)

        models_view = (IOS_DIR / "Features" / "Models" / "ModelsResourcesView.swift").read_text(encoding="utf-8")
        self.assertIn("DBG:", models_view)
        self.assertIn("syncLoadedSHA256", models_view)

    def test_project_yml_and_github_workflow_produce_unsigned_ipa(self) -> None:
        yml = (IOS_DIR / "project.yml").read_text(encoding="utf-8")
        self.assertIn("com.pinepocket.app", yml)
        self.assertIn("-lpinepocket_core", yml)
        self.assertIn("-lllama_ios", yml)
        self.assertIn("CODE_SIGNING_ALLOWED: NO", yml)
        self.assertIn("- path: Bridge", yml)
        self.assertIn("- path: Core", yml)
        self.assertIn("- path: Features", yml)
        self.assertNotIn("- path: .", yml)

        wf = WORKFLOW_PATH.read_text(encoding="utf-8")
        for token in (
            "aarch64-apple-ios",
            "GGML_METAL=ON",
            "GGML_OPENMP=OFF",
            "GGML_RPC=OFF",
            "PinePocket-v2-unsigned.ipa",
            "SHA256SUMS.txt",
            "cargo test --manifest-path crates/pinepocket-core/Cargo.toml",
            "contents: write",
            "pinepocket-v2.*",
            "publish_release",
            "release_tag",
            "gh release create",
            "--latest=false",
        ):
            self.assertIn(token, wf, f"Missing workflow token: {token}")
        self.assertNotIn("altool", wf)


if __name__ == "__main__":
    unittest.main()
