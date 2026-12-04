#!/usr/bin/env python3
"""
Apply SteamWave compile-time defaults to libs/hbb_common/src/config.rs.
Idempotent and strictly verified: aborts loudly if an expected upstream line
is missing.
"""

import os
import pathlib
import sys

SERVER_HOST = os.environ.get("STEAMWAVE_RENDEZVOUS_SERVER", "steamwave.shop").strip()
PUBLIC_KEY = os.environ.get(
    "STEAMWAVE_RS_PUB_KEY",
    "RSy7c05sgxbaptHUqEme6lbm9B770ri0Ge3Zkx6rkw4=",
).strip()

if not SERVER_HOST or not PUBLIC_KEY:
    raise SystemExit("STEAMWAVE_RENDEZVOUS_SERVER and STEAMWAVE_RS_PUB_KEY are required")

repo_root = pathlib.Path(__file__).resolve().parent.parent
config_rs = repo_root / "libs" / "hbb_common" / "src" / "config.rs"

if not config_rs.is_file():
    raise SystemExit(f"Missing submodule file: {config_rs}")

text = config_rs.read_text(encoding="utf-8")

replacements = [
    (
        'pub const RENDEZVOUS_SERVERS: &[&str] = &["rs-ny.rustdesk.com"];',
        f'pub const RENDEZVOUS_SERVERS: &[&str] = &["{SERVER_HOST}"];',
        "RENDEZVOUS_SERVERS",
    ),
    (
        'pub const RS_PUB_KEY: &str = "OeVuKk5nlHiXp+APNn0Y3pC1Iwpwn44JGqrQCsWqmBw=";',
        f'pub const RS_PUB_KEY: &str = "{PUBLIC_KEY}";',
        "RS_PUB_KEY",
    ),
    (
        '#[cfg(not(any(target_os = "android", target_os = "ios")))]\n'
        '            keys::OPTION_VIEW_STYLE => self.get_string(key, "original", vec!["adaptive"]),',
        '#[cfg(not(any(target_os = "android", target_os = "ios")))]\n'
        '            keys::OPTION_VIEW_STYLE => self.get_string(key, "adaptive", vec!["original"]),',
        "OPTION_VIEW_STYLE desktop default -> adaptive",
    ),
]

# Normalize CRLF just in case Windows checkout introduced it
newline = "\r\n" if "\r\n" in text else "\n"
norm = text.replace("\r\n", "\n")

for old, new, label in replacements:
    if new in norm:
        print(f"[steamwave-patch] already applied: {label}")
        continue
    if old not in norm:
        raise SystemExit(f"[steamwave-patch] FAILED: pattern not found for {label}")
    count = norm.count(old)
    if count != 1:
        raise SystemExit(f"[steamwave-patch] FAILED: expected 1 match for {label}, got {count}")
    norm = norm.replace(old, new, 1)
    print(f"[steamwave-patch] applied: {label}")

config_rs.write_text(norm.replace("\n", newline), encoding="utf-8")
print(f"[steamwave-patch] OK -> {config_rs}")
