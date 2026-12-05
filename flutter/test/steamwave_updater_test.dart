import 'dart:convert';
import 'dart:io';

import 'package:flutter_hbb/utils/steamwave_update_core.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('isNewerSteamWaveVersion', () {
    test('detects strictly newer steamwave build numbers including multi-digit', () {
      expect(
        isNewerSteamWaveVersion('1.5.3-steamwave.5', '1.5.3-steamwave.4'),
        isTrue,
      );
      expect(
        isNewerSteamWaveVersion('1.5.3-steamwave.10', '1.5.3-steamwave.9'),
        isTrue,
      );
      expect(
        isNewerSteamWaveVersion('v1.5.4-steamwave.1', '1.5.3-steamwave.99'),
        isTrue,
      );
    });

    test('rejects equal, downgrade, or malformed versions', () {
      expect(
        isNewerSteamWaveVersion('1.5.3-steamwave.4', '1.5.3-steamwave.4'),
        isFalse,
      );
      expect(
        isNewerSteamWaveVersion('1.5.3-steamwave.3', '1.5.3-steamwave.4'),
        isFalse,
      );
      expect(
        isNewerSteamWaveVersion('latest', '1.5.3-steamwave.4'),
        isFalse,
      );
    });
  });

  group('isTrustedSteamWaveUpdateUrl', () {
    test('allows official SteamWave GitHub releases and SteamWave domains', () {
      expect(
        isTrustedSteamWaveUpdateUrl(
          'https://github.com/FrankieScheuer/steamwave-remote/releases/download/v1.5.3-steamwave.5/SteamWave-Suporte-x64.exe',
        ),
        isTrue,
      );
      expect(
        isTrustedSteamWaveUpdateUrl(
          'https://steamwave.com.br/downloads/SteamWave-Suporte-x64.exe',
        ),
        isTrue,
      );
      expect(
        isTrustedSteamWaveUpdateUrl(
          'https://steamwave.shop/downloads/SteamWave-Suporte-x64.exe',
        ),
        isTrue,
      );
    });

    test('rejects insecure or untrusted origins', () {
      expect(
        isTrustedSteamWaveUpdateUrl(
          'http://steamwave.com.br/downloads/SteamWave-Suporte-x64.exe',
        ),
        isFalse,
      );
      expect(
        isTrustedSteamWaveUpdateUrl(
          'https://github.com/other/repo/releases/download/v1/app.exe',
        ),
        isFalse,
      );
      expect(
        isTrustedSteamWaveUpdateUrl(
          'https://steamwave.com.br.evil.example/SteamWave-Suporte-x64.exe',
        ),
        isFalse,
      );
    });
  });

  group('SteamWaveUpdateManifest.tryParseConfigJson', () {
    const validSha =
        '0ce61523e0d7bf4c0d39087f543bb098665c8e0766048e04dcedb80db65c543d';

    test('parses valid config response', () {
      final raw = jsonEncode({
        'enabled': true,
        'host': 'steamwave.shop',
        'customClient': {
          'version': '1.5.3-steamwave.5',
          'filename': 'SteamWave-Suporte-x64.exe',
          'url':
              'https://github.com/FrankieScheuer/steamwave-remote/releases/download/v1.5.3-steamwave.5/SteamWave-Suporte-x64.exe',
          'sha256': validSha.toUpperCase(),
        },
      });
      final manifest = SteamWaveUpdateManifest.tryParseConfigJson(raw);
      expect(manifest, isNotNull);
      expect(manifest!.version, '1.5.3-steamwave.5');
      expect(manifest.sha256, validSha);
    });

    test('rejects invalid sha256 or untrusted url', () {
      final badHash = jsonEncode({
        'enabled': true,
        'customClient': {
          'version': '1.5.3-steamwave.5',
          'url':
              'https://github.com/FrankieScheuer/steamwave-remote/releases/download/v1.5.3-steamwave.5/SteamWave-Suporte-x64.exe',
          'sha256': 'not-a-valid-hash',
        },
      });
      expect(SteamWaveUpdateManifest.tryParseConfigJson(badHash), isNull);

      final badUrl = jsonEncode({
        'enabled': true,
        'customClient': {
          'version': '1.5.3-steamwave.5',
          'url': 'https://evil.example/app.exe',
          'sha256': validSha,
        },
      });
      expect(SteamWaveUpdateManifest.tryParseConfigJson(badUrl), isNull);
    });
  });

  group('computeFileSha256 & swap script', () {
    test('computes exact SHA-256 of a file', () async {
      final dir = await Directory.systemTemp.createTemp('sw_updater_test_');
      try {
        final file = File('${dir.path}/sample.bin');
        await file.writeAsBytes(utf8.encode('abc'));
        final digest = await computeFileSha256(file);
        expect(
          digest,
          'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
        );
      } finally {
        await dir.delete(recursive: true);
      }
    });

    test('escapes single quotes and emits UTF-8 BOM for PowerShell 5.1', () {
      final script = buildWindowsSwapScript(
        mainPid: 4242,
        extractDir: r"C:\Users\João\AppData\Local\rustdesk",
        stagedExe: r"C:\Users\João\AppData\Local\SteamWave\updates\new.exe",
        targetExe: r"C:\Users\O'Connor\Área de Trabalho\SteamWave-Suporte-x64.exe",
        fallbackExe:
            r"C:\Users\João\AppData\Local\SteamWave\RemoteSupport\SteamWave-Suporte-x64.exe",
      );
      expect(script, contains(r"O''Connor\Área de Trabalho"));
      expect(script, contains(r'$mainPid = 4242'));
      final bytes = encodeUtf8WithBom(script);
      expect(bytes.sublist(0, 3), equals([0xEF, 0xBB, 0xBF]));
    });

    test('writes and consumes post-update marker exactly once', () async {
      final dir = await Directory.systemTemp.createTemp('sw_marker_test_');
      try {
        await writePostUpdateMarker(dir, '1.5.3-steamwave.4');
        final first = await consumePostUpdateMarker(dir, '1.5.3-steamwave.5');
        expect(first, '1.5.3-steamwave.4');
        final second = await consumePostUpdateMarker(dir, '1.5.3-steamwave.5');
        expect(second, isNull);

        await writePostUpdateMarker(dir, '1.5.3-steamwave.5');
        final same = await consumePostUpdateMarker(dir, '1.5.3-steamwave.5');
        expect(same, isNull);
      } finally {
        await dir.delete(recursive: true);
      }
    });
  });
}
