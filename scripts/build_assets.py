#!/usr/bin/env python3
"""Compile shared DNS rule lists into JS, Swift, JSON, and iOS .mobileconfig profiles."""

from __future__ import annotations

import argparse
import hashlib
import json
import plistlib
import re
import sys
import uuid
from pathlib import Path
from typing import Iterable

REPO_ROOT = Path(__file__).resolve().parent.parent
RULES_DIR = REPO_ROOT / "rules"
LABEL_RE = re.compile(r"^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$")


def normalize_domain(raw: str) -> str:
    """Normalize a DNS domain string (lowercase, stripped, no trailing dot)."""
    return raw.strip().lower().rstrip(".")


def validate_domain(domain: str) -> str:
    """Validate and return a normalized DNS domain name."""
    norm = normalize_domain(domain)
    if not norm or len(norm) > 253 or "." not in norm:
        raise ValueError(f"Invalid domain syntax: {domain!r}")
    labels = norm.split(".")
    for label in labels:
        if not LABEL_RE.match(label):
            raise ValueError(f"Invalid DNS label {label!r} in domain {domain!r}")
    return norm


def load_rule_file(path: Path) -> list[str]:
    """Read, validate, deduplicate, and sort domain rules from a text file."""
    if not path.is_file():
        raise FileNotFoundError(f"Missing rule file: {path}")
    domains: set[str] = set()
    for line_no, raw_line in enumerate(path.read_text(encoding="utf-8").splitlines(), start=1):
        cleaned = raw_line.split("#", 1)[0].strip()
        if not cleaned:
            continue
        try:
            domains.add(validate_domain(cleaned))
        except ValueError as exc:
            raise ValueError(f"{path}:{line_no}: {exc}") from exc
    return sorted(domains)


def load_all_rules(rules_dir: Path = RULES_DIR) -> dict[str, list[str]]:
    """Load allowlist, standard blocklist, and strict blocklist."""
    return {
        "allowlist": load_rule_file(rules_dir / "allowlist.txt"),
        "standard": load_rule_file(rules_dir / "blocklist-standard.txt"),
        "strict": load_rule_file(rules_dir / "blocklist-strict.txt"),
    }


def compute_rules_version(rules: dict[str, list[str]]) -> str:
    """Compute a deterministic content hash representing the rule lists."""
    canonical = json.dumps(rules, separators=(",", ":"), sort_keys=True).encode("utf-8")
    return hashlib.sha256(canonical).hexdigest()[:12]


def build_mobileconfig_bytes(
    *,
    server_url: str,
    profile_identifier: str,
    display_name: str,
    description: str,
    payload_identifier: str,
    payload_display_name: str,
    payload_description: str,
    server_addresses: Iterable[str] | None = None,
    allow_failover: bool = True,
    organization: str = "PineShield DNS",
    allow_local_http: bool = False,
) -> bytes:
    """Build and validate an Apple Encrypted DNS (.mobileconfig) XML plist."""
    is_local_http = allow_local_http and (
        server_url.startswith("http://127.0.0.1") or server_url.startswith("http://localhost")
    )
    if not server_url.startswith("https://") and not is_local_http:
        raise ValueError(f"DoH ServerURL must use https://, got {server_url!r}")

    dns_settings: dict[str, object] = {
        "DNSProtocol": "HTTPS",
        "ServerURL": server_url,
        "AllowFailover": bool(allow_failover),
    }
    if server_addresses:
        addrs = [str(addr).strip() for addr in server_addresses if str(addr).strip()]
        if addrs:
            dns_settings["ServerAddresses"] = addrs

    outer_uuid = str(uuid.uuid5(uuid.NAMESPACE_DNS, f"outer:{profile_identifier}")).upper()
    inner_uuid = str(uuid.uuid5(uuid.NAMESPACE_DNS, f"inner:{payload_identifier}")).upper()
    if outer_uuid == inner_uuid:
        raise ValueError("Outer and inner PayloadUUID must be distinct")

    inner_payload: dict[str, object] = {
        "DNSSettings": dns_settings,
        "PayloadDescription": payload_description,
        "PayloadDisplayName": payload_display_name,
        "PayloadIdentifier": payload_identifier,
        "PayloadType": "com.apple.dnsSettings.managed",
        "PayloadUUID": inner_uuid,
        "PayloadVersion": 1,
    }

    root_payload: dict[str, object] = {
        "PayloadContent": [inner_payload],
        "PayloadDescription": description,
        "PayloadDisplayName": display_name,
        "PayloadIdentifier": profile_identifier,
        "PayloadOrganization": organization,
        "PayloadRemovalDisallowed": False,
        "PayloadType": "Configuration",
        "PayloadUUID": outer_uuid,
        "PayloadVersion": 1,
    }

    xml_bytes = plistlib.dumps(root_payload, fmt=plistlib.FMT_XML, sort_keys=True)
    # Round-trip validation to ensure strict plist correctness.
    parsed = plistlib.loads(xml_bytes)
    if parsed.get("PayloadType") != "Configuration":
        raise ValueError("Generated plist failed root PayloadType validation")
    content = parsed.get("PayloadContent", [])
    if not content or content[0].get("PayloadType") != "com.apple.dnsSettings.managed":
        raise ValueError("Generated plist failed managed DNS PayloadType validation")
    return xml_bytes


def render_worker_rules_js(rules: dict[str, list[str]], version: str) -> bytes:
    """Render ES Module rule constants for Cloudflare Worker."""
    lines = [
        "// Auto-generated by scripts/build_assets.py — do not edit manually.",
        f"export const RULES_VERSION = {json.dumps(version)};",
        "",
        f"export const ALLOWLIST = new Set({json.dumps(rules['allowlist'], indent=2)});",
        "",
        f"export const BLOCKLIST_STANDARD = new Set({json.dumps(rules['standard'], indent=2)});",
        "",
        f"export const BLOCKLIST_STRICT = new Set({json.dumps(rules['strict'], indent=2)});",
        "",
    ]
    return "\n".join(lines).encode("utf-8")


def _swift_string_set(items: list[str], indent: str = "        ") -> str:
    if not items:
        return "[]"
    body = ",\n".join(f'{indent}{json.dumps(item)}' for item in items)
    return f"[\n{body}\n    ]"


def render_swift_rules(rules: dict[str, list[str]], version: str) -> bytes:
    """Render Swift Set constants for the iOS app and tunnel extension."""
    lines = [
        "// Auto-generated by scripts/build_assets.py — do not edit manually.",
        "",
        "import Foundation",
        "",
        "enum GeneratedRules {",
        f'    static let version = {json.dumps(version)}',
        "",
        f"    static let allowlist: Set<String> = {_swift_string_set(rules['allowlist'])}",
        "",
        f"    static let blocklistStandard: Set<String> = {_swift_string_set(rules['standard'])}",
        "",
        f"    static let blocklistStrict: Set<String> = {_swift_string_set(rules['strict'])}",
        "}",
        "",
    ]
    return "\n".join(lines).encode("utf-8")


def render_docs_rules_json(rules: dict[str, list[str]], version: str) -> bytes:
    """Render JSON rule bundle for the GitHub Pages interactive checker."""
    payload = {
        "version": version,
        "counts": {
            "allowlist": len(rules["allowlist"]),
            "standard": len(rules["standard"]),
            "strict": len(rules["strict"]),
        },
        "allowlist": rules["allowlist"],
        "standard": rules["standard"],
        "strict": rules["strict"],
    }
    return (json.dumps(payload, indent=2) + "\n").encode("utf-8")


def generate_all_outputs(repo_root: Path = REPO_ROOT) -> tuple[dict[str, list[str]], str, dict[Path, bytes]]:
    """Build all generated artifact byte contents in memory."""
    rules = load_all_rules(repo_root / "rules")
    version = compute_rules_version(rules)

    adguard_profile = build_mobileconfig_bytes(
        server_url="https://dns.adguard-dns.com/dns-query",
        server_addresses=[
            "94.140.14.14",
            "94.140.15.15",
            "2a10:50c0::ad1:ff",
            "2a10:50c0::ad2:ff",
        ],
        profile_identifier="com.pineshield.dns.profile.adguard",
        display_name="PineShield DNS (AdGuard - Khuyên dùng)",
        description=(
            "Cấu hình Encrypted DNS (DoH) sử dụng AdGuard DNS giúp chặn mạng quảng cáo "
            "và tracker trên iOS 18–27 mà không cần cài ứng dụng."
        ),
        payload_identifier="com.pineshield.dns.managed.adguard",
        payload_display_name="PineShield AdGuard DoH",
        payload_description="Chặn quảng cáo & tracker qua DNS-over-HTTPS (AdGuard DNS)",
        allow_failover=True,
    )

    mullvad_profile = build_mobileconfig_bytes(
        server_url="https://adblock.dns.mullvad.net/dns-query",
        server_addresses=[
            "194.242.2.3",
            "2a07:e340::3",
        ],
        profile_identifier="com.pineshield.dns.profile.mullvad",
        display_name="PineShield DNS (Mullvad AdBlock - Dự phòng)",
        description=(
            "Cấu hình Encrypted DNS (DoH) sử dụng Mullvad AdBlock DNS cho iOS 18–27, "
            "ưu tiên quyền riêng tư và không lưu nhật ký."
        ),
        payload_identifier="com.pineshield.dns.managed.mullvad",
        payload_display_name="PineShield Mullvad DoH",
        payload_description="Chặn quảng cáo & tracker qua DNS-over-HTTPS (Mullvad DNS)",
        allow_failover=True,
    )

    outputs: dict[Path, bytes] = {
        repo_root / "worker" / "src" / "rules-generated.js": render_worker_rules_js(rules, version),
        repo_root / "ios" / "Shared" / "GeneratedRules.swift": render_swift_rules(rules, version),
        repo_root / "docs" / "rules.json": render_docs_rules_json(rules, version),
        repo_root / "docs" / "profiles" / "pineshield-adguard.mobileconfig": adguard_profile,
        repo_root / "docs" / "profiles" / "pineshield-mullvad.mobileconfig": mullvad_profile,
    }
    return rules, version, outputs


def write_or_check(check_only: bool = False, repo_root: Path = REPO_ROOT) -> int:
    """Write generated assets or verify they match disk exactly."""
    rules, version, outputs = generate_all_outputs(repo_root)
    stale: list[Path] = []

    for path, expected_bytes in outputs.items():
        if check_only:
            if not path.is_file() or path.read_bytes() != expected_bytes:
                stale.append(path)
        else:
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(expected_bytes)

    counts = (
        f"allowlist={len(rules['allowlist'])}, "
        f"standard={len(rules['standard'])}, "
        f"strict={len(rules['strict'])}"
    )
    if check_only:
        if stale:
            print(f"ERROR: Out-of-sync generated files ({counts}, version={version}):", file=sys.stderr)
            for item in stale:
                print(f"  - {item.relative_to(repo_root)}", file=sys.stderr)
            print("Run `python scripts/build_assets.py` to regenerate.", file=sys.stderr)
            return 1
        print(f"OK: All {len(outputs)} generated assets are in sync ({counts}, version={version}).")
        return 0

    print(f"Generated {len(outputs)} assets ({counts}, version={version}):")
    for path in outputs:
        print(f"  - {path.relative_to(repo_root)}")
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Compile PineShield DNS rules and mobileconfig assets.")
    parser.add_argument(
        "--check",
        action="store_true",
        help="Verify generated files match rules/ without modifying disk.",
    )
    args = parser.parse_args(argv)
    return write_or_check(check_only=args.check)


if __name__ == "__main__":
    raise SystemExit(main())
