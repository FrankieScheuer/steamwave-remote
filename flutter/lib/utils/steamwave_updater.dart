import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_hbb/utils/multi_window_manager.dart';
import 'package:flutter_hbb/utils/steamwave_update_core.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:window_manager/window_manager.dart';

export 'package:flutter_hbb/utils/steamwave_update_core.dart';

enum SteamWaveUpdateStatus {
  idle,
  checking,
  downloading,
  verifying,
  readyToRestart,
  restarting,
  upToDate,
  error,
}

class SteamWaveUpdater {
  SteamWaveUpdater._();

  static final SteamWaveUpdater instance = SteamWaveUpdater._();

  final Rx<SteamWaveUpdateStatus> status = SteamWaveUpdateStatus.idle.obs;
  final RxDouble progress = 0.0.obs;
  final RxString targetVersion = ''.obs;
  final RxString errorMessage = ''.obs;

  String? _stagedExePath;
  bool _started = false;
  bool _busy = false;
  Timer? _periodicTimer;

  void startAutoCheck() {
    if (_started) return;
    if (!isWindows || desktopType != DesktopType.main) return;
    _started = true;

    Future.delayed(const Duration(milliseconds: 1500), () async {
      final fromVer = await consumePostUpdateMarker(
        Directory(_updatesDirPath()),
        kSteamWaveBuildVersion,
      );
      if (fromVer != null) {
        showToast(
          'SteamWave Suporte atualizado para ${shortSteamWaveVersionLabel(kSteamWaveBuildVersion)}!',
        );
      }
    });

    Future.delayed(const Duration(seconds: 2), () {
      checkAndUpdate(manual: false);
    });
    _periodicTimer?.cancel();
    _periodicTimer = Timer.periodic(const Duration(hours: 2), (_) {
      if (status.value == SteamWaveUpdateStatus.idle ||
          status.value == SteamWaveUpdateStatus.upToDate ||
          status.value == SteamWaveUpdateStatus.error) {
        checkAndUpdate(manual: false);
      }
    });
  }

  Future<void> checkAndUpdate({bool manual = false}) async {
    if (!isWindows || desktopType != DesktopType.main) return;
    if (_busy) return;
    if (status.value == SteamWaveUpdateStatus.readyToRestart &&
        _stagedExePath != null &&
        File(_stagedExePath!).existsSync()) {
      if (manual) {
        await applyUpdateAndRestart();
      }
      return;
    }

    _busy = true;
    errorMessage.value = '';
    if (manual) {
      status.value = SteamWaveUpdateStatus.checking;
    }

    try {
      final manifest = await _fetchManifest();
      if (manifest == null) {
        if (manual) {
          status.value = SteamWaveUpdateStatus.error;
          errorMessage.value = 'Não foi possível verificar atualizações.';
        } else {
          status.value = SteamWaveUpdateStatus.idle;
        }
        return;
      }

      if (!isNewerSteamWaveVersion(manifest.version, kSteamWaveBuildVersion)) {
        status.value = SteamWaveUpdateStatus.upToDate;
        if (manual) {
          showToast('Você já está na versão mais recente ($kSteamWaveBuildVersion).');
        }
        return;
      }

      targetVersion.value = manifest.version;
      final stagedPath = await _downloadAndVerify(manifest);
      if (stagedPath == null) {
        status.value = SteamWaveUpdateStatus.error;
        if (errorMessage.value.isEmpty) {
          errorMessage.value = 'Falha na validação SHA-256 da atualização.';
        }
        return;
      }

      _stagedExePath = stagedPath;
      final inSession = await _hasActiveSupportSession();
      if (inSession) {
        status.value = SteamWaveUpdateStatus.readyToRestart;
      } else {
        status.value = SteamWaveUpdateStatus.restarting;
        await Future.delayed(const Duration(milliseconds: 1200));
        await applyUpdateAndRestart();
      }
    } catch (e) {
      debugPrint('[SteamWaveUpdater] error: $e');
      if (manual) {
        status.value = SteamWaveUpdateStatus.error;
        errorMessage.value = 'Erro ao atualizar. Tente novamente.';
      } else {
        status.value = SteamWaveUpdateStatus.idle;
      }
    } finally {
      _busy = false;
    }
  }

  Future<SteamWaveUpdateManifest?> _fetchManifest() async {
    final client = http.Client();
    try {
      for (final endpoint in kSteamWaveUpdateConfigUrls) {
        try {
          final resp = await client
              .get(
                Uri.parse(endpoint),
                headers: const {
                  'Accept': 'application/json',
                  'Cache-Control': 'no-cache',
                  'User-Agent': 'SteamWave-Suporte/$kSteamWaveBuildVersion',
                },
              )
              .timeout(const Duration(seconds: 12));
          if (resp.statusCode == 200) {
            final manifest = SteamWaveUpdateManifest.tryParseConfigJson(resp.body);
            if (manifest != null) return manifest;
          }
        } catch (e) {
          debugPrint('[SteamWaveUpdater] config fetch failed ($endpoint): $e');
        }
      }
      return null;
    } finally {
      client.close();
    }
  }

  String _updatesDirPath() {
    final localAppData =
        Platform.environment['LOCALAPPDATA'] ?? Directory.systemTemp.path;
    return p.join(localAppData, 'SteamWave', 'RemoteSupport', 'updates');
  }

  String _fallbackExePath() {
    final localAppData =
        Platform.environment['LOCALAPPDATA'] ?? Directory.systemTemp.path;
    return p.join(
      localAppData,
      'SteamWave',
      'RemoteSupport',
      'SteamWave-Suporte-x64.exe',
    );
  }

  Future<String?> _downloadAndVerify(SteamWaveUpdateManifest manifest) async {
    final updatesDir = Directory(_updatesDirPath());
    if (!updatesDir.existsSync()) {
      updatesDir.createSync(recursive: true);
    }

    final safeVersion =
        manifest.version.replaceAll(RegExp(r'[^0-9A-Za-z._-]'), '_');
    final finalFile =
        File(p.join(updatesDir.path, 'SteamWave-Suporte-$safeVersion.exe'));
    final partFile = File('${finalFile.path}.part');

    // Reuse an already-downloaded file if its SHA-256 already matches.
    if (finalFile.existsSync()) {
      status.value = SteamWaveUpdateStatus.verifying;
      final existingHash = await computeFileSha256(finalFile);
      if (existingHash == manifest.sha256) {
        return finalFile.path;
      }
      try {
        finalFile.deleteSync();
      } catch (_) {}
    }

    status.value = SteamWaveUpdateStatus.downloading;
    progress.value = 0.0;

    final client = http.Client();
    IOSink? sink;
    try {
      if (partFile.existsSync()) {
        partFile.deleteSync();
      }

      final request = http.Request('GET', Uri.parse(manifest.url));
      request.headers['User-Agent'] =
          'SteamWave-Suporte/$kSteamWaveBuildVersion';
      final response =
          await client.send(request).timeout(const Duration(seconds: 30));

      if (response.statusCode != 200) {
        errorMessage.value =
            'Download falhou (HTTP ${response.statusCode}).';
        return null;
      }
      if (response.request != null &&
          response.request!.url.scheme.toLowerCase() != 'https') {
        errorMessage.value = 'Redirecionamento inseguro bloqueado.';
        return null;
      }

      final total = response.contentLength ?? 0;
      var received = 0;
      sink = partFile.openWrite();

      await for (final chunk in response.stream) {
        sink.add(chunk);
        received += chunk.length;
        if (total > 0) {
          progress.value = (received / total).clamp(0.0, 1.0);
        }
      }
      await sink.flush();
      await sink.close();
      sink = null;

      status.value = SteamWaveUpdateStatus.verifying;
      final actualHash = await computeFileSha256(partFile);
      if (actualHash != manifest.sha256) {
        debugPrint(
            '[SteamWaveUpdater] SHA-256 mismatch! expected=${manifest.sha256} actual=$actualHash');
        try {
          partFile.deleteSync();
        } catch (_) {}
        errorMessage.value = 'Arquivo corrompido (SHA-256 inválido).';
        return null;
      }

      if (finalFile.existsSync()) {
        finalFile.deleteSync();
      }
      partFile.renameSync(finalFile.path);
      return finalFile.path;
    } catch (e) {
      debugPrint('[SteamWaveUpdater] download error: $e');
      try {
        await sink?.close();
      } catch (_) {}
      try {
        if (partFile.existsSync()) partFile.deleteSync();
      } catch (_) {}
      errorMessage.value = 'Falha ao baixar atualização.';
      return null;
    } finally {
      client.close();
    }
  }

  Future<bool> _hasActiveSupportSession() async {
    try {
      if (stateGlobal.videoConnCount.value > 0) return true;
      if (gFFI.serverModel.clients.any((c) => !c.disconnected)) return true;
      final activeWindows = rustDeskWinManager.getActiveWindows();
      if (activeWindows.any((id) => id != kMainWindowId)) return true;
    } catch (_) {
      return true;
    }

    // Also verify no Windows incoming Connection Manager (--cm) process is active.
    try {
      final result = await Process.run(
        'powershell.exe',
        const [
          '-NoProfile',
          '-WindowStyle',
          'Hidden',
          '-Command',
          r"$p = Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object { $_.Name -ieq 'rustdesk.exe' -and $_.CommandLine -match '(^|\s)--cm(\s|$)' }; if ($p) { 'BUSY' } else { 'IDLE' }",
        ],
        runInShell: false,
      ).timeout(const Duration(seconds: 4));
      final out = result.stdout.toString().trim().toUpperCase();
      if (out != 'IDLE') return true;
    } catch (_) {
      // Conservative fallback: do not force-restart if session state is uncertain.
      return true;
    }

    return false;
  }

  Future<void> applyUpdateAndRestart() async {
    if (!isWindows) return;
    final staged = _stagedExePath;
    if (staged == null || !File(staged).existsSync()) {
      status.value = SteamWaveUpdateStatus.error;
      errorMessage.value = 'Pacote de atualização não encontrado.';
      return;
    }

    status.value = SteamWaveUpdateStatus.restarting;

    final envTarget =
        (Platform.environment['STEAMWAVE_PORTABLE_EXE'] ?? '').trim();
    final fallbackExe = _fallbackExePath();
    final targetExe =
        envTarget.toLowerCase().endsWith('.exe') ? envTarget : fallbackExe;
    final extractDir = p.dirname(Platform.resolvedExecutable);

    final scriptContent = buildWindowsSwapScript(
      mainPid: pid,
      extractDir: extractDir,
      stagedExe: staged,
      targetExe: targetExe,
      fallbackExe: fallbackExe,
    );

    final scriptPath = p.join(
      Directory.systemTemp.path,
      'steamwave-apply-update-$pid.ps1',
    );
    await File(scriptPath).writeAsBytes(
      encodeUtf8WithBom(scriptContent),
      flush: true,
    );
    await writePostUpdateMarker(
      Directory(_updatesDirPath()),
      kSteamWaveBuildVersion,
    );

    await Process.start(
      'powershell.exe',
      [
        '-NoProfile',
        '-WindowStyle',
        'Hidden',
        '-ExecutionPolicy',
        'Bypass',
        '-File',
        scriptPath,
      ],
      mode: ProcessStartMode.detached,
    );

    try {
      await rustDeskWinManager.closeAllSubWindows();
    } catch (_) {}
    await Future.delayed(const Duration(milliseconds: 120));
    try {
      await windowManager.setPreventClose(false);
      await windowManager.close();
    } catch (_) {}
    exit(0);
  }
}

class SteamWaveUpdateCard extends StatelessWidget {
  const SteamWaveUpdateCard({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    if (!isWindows) return const SizedBox.shrink();
    final updater = SteamWaveUpdater.instance;
    return Obx(() {
      final st = updater.status.value;
      if (st == SteamWaveUpdateStatus.idle ||
          st == SteamWaveUpdateStatus.upToDate) {
        return const SizedBox.shrink();
      }

      final ver = updater.targetVersion.value;
      final pct = (updater.progress.value * 100).round();

      Color accent = const Color(0xFF4A83D6);
      IconData icon = Icons.system_update_alt_rounded;
      String title = 'Atualização SteamWave';
      String subtitle = '';

      switch (st) {
        case SteamWaveUpdateStatus.checking:
          title = 'Verificando atualização...';
          subtitle = 'Consultando servidor SteamWave';
          break;
        case SteamWaveUpdateStatus.downloading:
          title = 'Atualizando ($ver)';
          subtitle = pct > 0 ? 'Baixando nova versão: $pct%' : 'Baixando nova versão...';
          break;
        case SteamWaveUpdateStatus.verifying:
          title = 'Verificando integridade';
          subtitle = 'Validando assinatura SHA-256...';
          break;
        case SteamWaveUpdateStatus.readyToRestart:
          accent = const Color(0xFF2EA043);
          icon = Icons.restart_alt_rounded;
          title = 'Atualização pronta ($ver)';
          subtitle = 'Finalize a sessão atual e clique abaixo para aplicar.';
          break;
        case SteamWaveUpdateStatus.restarting:
          accent = const Color(0xFF2EA043);
          icon = Icons.autorenew_rounded;
          title = 'Aplicando atualização';
          subtitle = 'Reiniciando SteamWave Suporte...';
          break;
        case SteamWaveUpdateStatus.error:
          accent = const Color(0xFFD97706);
          icon = Icons.warning_amber_rounded;
          title = 'Atualização indisponível';
          subtitle = updater.errorMessage.value.isNotEmpty
              ? updater.errorMessage.value
              : 'Tente novamente em instantes.';
          break;
        case SteamWaveUpdateStatus.idle:
        case SteamWaveUpdateStatus.upToDate:
          return const SizedBox.shrink();
      }

      return Container(
        margin: const EdgeInsets.only(left: 20, right: 16, top: 4, bottom: 10),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: accent.withOpacity(0.12),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: accent.withOpacity(0.35)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 15, color: accent),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: Theme.of(context).textTheme.titleLarge?.color,
                    ),
                  ),
                ),
              ],
            ),
            if (subtitle.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                subtitle,
                style: TextStyle(
                  fontSize: 11,
                  height: 1.3,
                  color: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.color
                      ?.withOpacity(0.85),
                ),
              ),
            ],
            if (st == SteamWaveUpdateStatus.downloading ||
                st == SteamWaveUpdateStatus.verifying ||
                st == SteamWaveUpdateStatus.checking) ...[
              const SizedBox(height: 7),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  minHeight: 4,
                  value: st == SteamWaveUpdateStatus.downloading &&
                          updater.progress.value > 0
                      ? updater.progress.value
                      : null,
                  color: accent,
                  backgroundColor: accent.withOpacity(0.2),
                ),
              ),
            ],
            if (st == SteamWaveUpdateStatus.readyToRestart) ...[
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                height: 30,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF2EA043),
                    foregroundColor: Colors.white,
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(6),
                    ),
                  ),
                  onPressed: () => updater.applyUpdateAndRestart(),
                  child: const Text(
                    'Reiniciar e atualizar',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                  ),
                ),
              ),
            ],
            if (st == SteamWaveUpdateStatus.error) ...[
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                height: 28,
                child: OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: accent,
                    side: BorderSide(color: accent.withOpacity(0.5)),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(6),
                    ),
                  ),
                  onPressed: () => updater.checkAndUpdate(manual: true),
                  child: const Text(
                    'Tentar novamente',
                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
                  ),
                ),
              ),
            ],
          ],
        ),
      );
    });
  }
}
