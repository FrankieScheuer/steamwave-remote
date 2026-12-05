#!/usr/bin/env python3
"""
Apply SteamWave compile-time defaults to libs/hbb_common/src/config.rs.
Idempotent and strictly verified: aborts loudly if an expected upstream line
is missing.
"""

import os
import pathlib
import re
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
    (
        '            keys::OPTION_ENABLE_FILE_COPY_PASTE => self.get_string(key, "Y", vec!["", "N"]),',
        '            keys::OPTION_ENABLE_FILE_COPY_PASTE => self.get_string(key, "Y", vec!["", "N"]),\n'
        '            "show_remote_cursor" => self.get_string(key, "Y", vec!["", "N"]),',
        "show_remote_cursor default -> Y",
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

# Default host approval mode to Click-only (AnyDesk style: no one-time password needed)
pw_rs = repo_root / "libs" / "hbb_common" / "src" / "password_security.rs"
if not pw_rs.is_file():
    raise SystemExit(f"Missing submodule file: {pw_rs}")

pw_text = pw_rs.read_text(encoding="utf-8")
pw_newline = "\r\n" if "\r\n" in pw_text else "\n"
pw_norm = pw_text.replace("\r\n", "\n")

old_approve = (
    'pub fn approve_mode() -> ApproveMode {\n'
    '    let mode = Config::get_option("approve-mode");\n'
    '    if mode == "password" {\n'
    '        ApproveMode::Password\n'
    '    } else if mode == "click" {\n'
    '        ApproveMode::Click\n'
    '    } else {\n'
    '        ApproveMode::Both\n'
    '    }\n'
    '}'
)
new_approve = (
    'pub fn approve_mode() -> ApproveMode {\n'
    '    let mode = Config::get_option("approve-mode");\n'
    '    if mode == "password" {\n'
    '        ApproveMode::Password\n'
    '    } else if mode == "both" {\n'
    '        ApproveMode::Both\n'
    '    } else {\n'
    '        ApproveMode::Click\n'
    '    }\n'
    '}'
)

if new_approve in pw_norm:
    print("[steamwave-patch] already applied: approve_mode default -> Click")
elif old_approve in pw_norm:
    pw_norm = pw_norm.replace(old_approve, new_approve, 1)
    pw_rs.write_text(pw_norm.replace("\n", pw_newline), encoding="utf-8")
    print(f"[steamwave-patch] applied: approve_mode default -> Click -> {pw_rs}")
else:
    raise SystemExit("[steamwave-patch] FAILED: pattern not found for approve_mode()")

# Keep embedded Dart auto-updater build version aligned with release tag when provided
steamwave_version = os.environ.get("STEAMWAVE_VERSION", "").strip().lstrip("v")
if steamwave_version:
    updater_core = (
        repo_root / "flutter" / "lib" / "utils" / "steamwave_update_core.dart"
    )
    if not updater_core.is_file():
        raise SystemExit(f"Missing updater core file: {updater_core}")
    core_text = updater_core.read_text(encoding="utf-8")
    core_newline = "\r\n" if "\r\n" in core_text else "\n"
    core_norm = core_text.replace("\r\n", "\n")
    updated_core, count = re.subn(
        r"const String kSteamWaveBuildVersion = '[^']+';",
        f"const String kSteamWaveBuildVersion = '{steamwave_version}';",
        core_norm,
        count=1,
    )
    if count != 1:
        raise SystemExit(
            "[steamwave-patch] FAILED: kSteamWaveBuildVersion not found in steamwave_update_core.dart"
        )
    if updated_core != core_norm:
        updater_core.write_text(
            updated_core.replace("\n", core_newline), encoding="utf-8"
        )
        print(
            f"[steamwave-patch] applied: kSteamWaveBuildVersion -> {steamwave_version}"
        )
    else:
        print(
            f"[steamwave-patch] already applied: kSteamWaveBuildVersion -> {steamwave_version}"
        )
