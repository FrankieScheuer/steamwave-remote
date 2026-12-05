import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

/// Embedded build version for SteamWave Suporte.
/// Kept in sync with CI release tags via `steamwave/apply-patches.py`.
const String kSteamWaveBuildVersion = '1.5.3-steamwave.5';

const List<String> kSteamWaveUpdateConfigUrls = [
  'https://steamwave.com.br/api/support/remote/config',
  'https://steamwave.shop/api/support/remote/config',
];

const String kSteamWaveGitHubReleasePrefix =
    '/FrankieScheuer/steamwave-remote/releases/download/';

final RegExp _sha256HexPattern = RegExp(r'^[a-f0-9]{64}$');
final RegExp _versionPattern =
    RegExp(r'^v?(\d+)\.(\d+)\.(\d+)(?:-steamwave\.(\d+))?$');

class SteamWaveUpdateManifest {
  final String version;
  final String filename;
  final String url;
  final String sha256;

  const SteamWaveUpdateManifest({
    required this.version,
    required this.filename,
    required this.url,
    required this.sha256,
  });

  static SteamWaveUpdateManifest? tryParseConfigJson(String rawBody) {
    try {
      final decoded = jsonDecode(rawBody);
      if (decoded is! Map<String, dynamic>) return null;
      if (decoded['enabled'] == false) return null;
      final client = decoded['customClient'];
      if (client is! Map<String, dynamic>) return null;

      final version =
          (client['version'] ?? '').toString().trim().replaceFirst(RegExp(r'^v'), '');
      final filename = (client['filename'] ?? 'SteamWave-Suporte-x64.exe')
          .toString()
          .trim();
      final url = (client['url'] ?? '').toString().trim();
      final digest = (client['sha256'] ?? '').toString().trim().toLowerCase();

      if (_parseVersionTuple(version) == null) return null;
      if (!isTrustedSteamWaveUpdateUrl(url)) return null;
      if (!isValidSha256Hex(digest)) return null;

      return SteamWaveUpdateManifest(
        version: version,
        filename: filename.isEmpty ? 'SteamWave-Suporte-x64.exe' : filename,
        url: url,
        sha256: digest,
      );
    } catch (_) {
      return null;
    }
  }
}

bool isValidSha256Hex(String value) {
  return _sha256HexPattern.hasMatch(value.trim().toLowerCase());
}

bool isTrustedSteamWaveUpdateUrl(String rawUrl) {
  final uri = Uri.tryParse(rawUrl.trim());
  if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
    return false;
  }
  final host = uri.host.toLowerCase();
  if (host == 'steamwave.com.br' || host == 'steamwave.shop') {
    return uri.path.isNotEmpty;
  }
  if (host == 'github.com') {
    return uri.path.startsWith(kSteamWaveGitHubReleasePrefix) &&
        uri.path.toLowerCase().endsWith('.exe');
  }
  return false;
}

List<int>? _parseVersionTuple(String raw) {
  final match = _versionPattern.firstMatch(raw.trim());
  if (match == null) return null;
  final major = int.tryParse(match.group(1) ?? '');
  final minor = int.tryParse(match.group(2) ?? '');
  final patch = int.tryParse(match.group(3) ?? '');
  final build = int.tryParse(match.group(4) ?? '0');
  if (major == null || minor == null || patch == null || build == null) {
    return null;
  }
  return [major, minor, patch, build];
}

/// Returns true strictly when [remote] represents a newer release than [current].
bool isNewerSteamWaveVersion(String remote, String current) {
  final r = _parseVersionTuple(remote);
  final c = _parseVersionTuple(current);
  if (r == null || c == null) return false;
  for (var i = 0; i < 4; i++) {
    if (r[i] != c[i]) {
      return r[i] > c[i];
    }
  }
  return false;
}

/// Short human-friendly label like `v4` for `1.5.3-steamwave.4`.
String shortSteamWaveVersionLabel(String version) {
  final tuple = _parseVersionTuple(version);
  if (tuple == null) return version;
  return tuple[3] > 0
      ? 'v${tuple[0]}.${tuple[1]}.${tuple[2]}-sw.${tuple[3]}'
      : 'v${tuple[0]}.${tuple[1]}.${tuple[2]}';
}

Future<String> computeFileSha256(File file) async {
  final digest = await sha256.bind(file.openRead()).first;
  return digest.toString().toLowerCase();
}

String escapePowerShellSingleQuoted(String value) {
  return value.replaceAll("'", "''");
}

List<int> encodeUtf8WithBom(String text) {
  return <int>[0xEF, 0xBB, 0xBF, ...utf8.encode(text)];
}

const String kSteamWaveUpdatedFromMarker = '.updated-from';

Future<void> writePostUpdateMarker(
    Directory updatesDir, String fromVersion) async {
  try {
    if (!updatesDir.existsSync()) {
      updatesDir.createSync(recursive: true);
    }
    final marker = File(
        '${updatesDir.path}${Platform.pathSeparator}$kSteamWaveUpdatedFromMarker');
    await marker.writeAsString(fromVersion.trim(), flush: true);
  } catch (_) {}
}

/// Returns the previous version string once after an auto-update restart,
/// deleting the marker file so the toast is shown only once.
Future<String?> consumePostUpdateMarker(
    Directory updatesDir, String currentVersion) async {
  try {
    final marker = File(
        '${updatesDir.path}${Platform.pathSeparator}$kSteamWaveUpdatedFromMarker');
    if (!marker.existsSync()) return null;
    final fromVersion = (await marker.readAsString()).trim();
    try {
      marker.deleteSync();
    } catch (_) {}
    if (fromVersion.isEmpty || fromVersion == currentVersion.trim()) {
      return null;
    }
    return fromVersion;
  } catch (_) {
    return null;
  }
}

String buildWindowsSwapScript({
  required int mainPid,
  required String extractDir,
  required String stagedExe,
  required String targetExe,
  required String fallbackExe,
}) {
  final escExtract = escapePowerShellSingleQuoted(extractDir);
  final escStaged = escapePowerShellSingleQuoted(stagedExe);
  final escTarget = escapePowerShellSingleQuoted(targetExe);
  final escFallback = escapePowerShellSingleQuoted(fallbackExe);

  return '''
\$ErrorActionPreference = 'SilentlyContinue'
\$mainPid = $mainPid
\$extractDir = '$escExtract'
\$stagedExe = '$escStaged'
\$targetExe = '$escTarget'
\$fallbackExe = '$escFallback'

# 1. Wait for the main Flutter process to exit cleanly
for (\$i = 0; \$i -lt 25; \$i++) {
  if (-not (Get-Process -Id \$mainPid -ErrorAction SilentlyContinue)) { break }
  Start-Sleep -Milliseconds 300
}
if (Get-Process -Id \$mainPid -ErrorAction SilentlyContinue) {
  Stop-Process -Id \$mainPid -Force -ErrorAction SilentlyContinue
  Start-Sleep -Milliseconds 400
}

# 2. Stop lingering helper processes from the portable extraction folder so re-extraction never hits file locks
if (\$extractDir -and (Test-Path -LiteralPath \$extractDir)) {
  \$normExtract = \$extractDir.TrimEnd('\\').ToLowerInvariant() + '\\'
  try {
    \$procs = Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object {
      \$_.ExecutablePath -and \$_.ExecutablePath.ToLowerInvariant().StartsWith(\$normExtract)
    }
    foreach (\$p in \$procs) {
      Stop-Process -Id \$p.ProcessId -Force -ErrorAction SilentlyContinue
    }
  } catch {}
  Start-Sleep -Milliseconds 600
}

function Copy-AtomicExe([string]\$src, [string]\$dst) {
  \$dir = Split-Path -Parent \$dst
  if (\$dir -and -not (Test-Path -LiteralPath \$dir)) {
    New-Item -ItemType Directory -Path \$dir -Force | Out-Null
  }
  \$tmp = "\$dst.updating"
  for (\$attempt = 0; \$attempt -lt 15; \$attempt++) {
    try {
      Copy-Item -LiteralPath \$src -Destination \$tmp -Force -ErrorAction Stop
      Move-Item -LiteralPath \$tmp -Destination \$dst -Force -ErrorAction Stop
      return \$true
    } catch {
      Remove-Item -LiteralPath \$tmp -Force -ErrorAction SilentlyContinue
      Start-Sleep -Milliseconds 400
    }
  }
  return \$false
}

# 3. Replace the portable launcher in place (or fall back to LocalAppData if original folder is read-only)
\$launchExe = \$stagedExe
if (Test-Path -LiteralPath \$stagedExe) {
  if (\$targetExe -and (Copy-AtomicExe \$stagedExe \$targetExe)) {
    \$launchExe = \$targetExe
  } elseif (\$fallbackExe -and (Copy-AtomicExe \$stagedExe \$fallbackExe)) {
    \$launchExe = \$fallbackExe
  }
}

if (\$launchExe -ne \$stagedExe) {
  Remove-Item -LiteralPath \$stagedExe -Force -ErrorAction SilentlyContinue
}

# 4. Relaunch updated SteamWave Suporte
if (\$launchExe -and (Test-Path -LiteralPath \$launchExe)) {
  \$workDir = Split-Path -Parent \$launchExe
  Start-Process -FilePath \$launchExe -WorkingDirectory \$workDir
}

Remove-Item -LiteralPath \$PSCommandPath -Force -ErrorAction SilentlyContinue
''';
}
