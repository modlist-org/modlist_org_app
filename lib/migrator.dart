import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

const String neoUmmLatestReleaseUrl =
    'https://api.github.com/repos/modlist-org/NeoUMM/releases/latest';
const String neoUmmFallbackUrl = 'https://neoumm.modlist.org';
const String migratorUserAgent = 'modlist-org-migrator/0.9.0';
const String windowsSetupAssetName = 'NeoUMM-Setup-windows-x64.exe';
const String windowsInstalledExecutableName = 'neoumm-installer.exe';

enum TargetOs { windows, linux, macos }

enum TargetArch { x64, arm64 }

enum MigrationPhase {
  checking,
  downloading,
  verifying,
  launching,
  failed,
}

class MigrationProgress {
  final MigrationPhase phase;
  final String message;
  final double? fraction;
  final String? error;

  const MigrationProgress({
    required this.phase,
    required this.message,
    this.fraction,
    this.error,
  });
}

class MigrationException implements Exception {
  final String message;
  const MigrationException(this.message);

  @override
  String toString() => message;
}

class ReleaseAsset {
  final String tagName;
  final String name;
  final Uri downloadUrl;
  final String expectedSha256;
  final int? size;

  const ReleaseAsset({
    required this.tagName,
    required this.name,
    required this.downloadUrl,
    required this.expectedSha256,
    this.size,
  });

  bool get isWindowsSetup => name == windowsSetupAssetName;
}

List<String> expectedAssetNames(TargetOs os, TargetArch arch) {
  return switch ((os, arch)) {
    (TargetOs.windows, TargetArch.x64) => const [
      windowsSetupAssetName,
      'neoumm-installer-windows-x64.exe',
    ],
    (TargetOs.linux, TargetArch.x64) => const ['neoumm-installer-linux-x64'],
    (TargetOs.macos, TargetArch.arm64) => const ['neoumm-installer-macos-arm64'],
    (TargetOs.macos, TargetArch.x64) => const ['neoumm-installer-macos-x64'],
    _ => const [],
  };
}

final RegExp _sha256DigestPattern = RegExp(
  r'^sha256:([0-9a-fA-F]{64})$',
  caseSensitive: false,
);

/// Parses a GitHub release asset `digest` field (`sha256:<64 hex chars>`).
/// Returns lowercase hex on success, or null if missing/malformed.
String? parseSha256Digest(Object? raw) {
  if (raw is! String) return null;
  final match = _sha256DigestPattern.firstMatch(raw.trim());
  return match?.group(1)?.toLowerCase();
}

TargetArch? parseArchFromPlatformVersion(String platformVersion) {
  final lower = platformVersion.toLowerCase();
  if (lower.contains('_arm64')) return TargetArch.arm64;
  if (lower.contains('_x64')) return TargetArch.x64;
  return null;
}

TargetArch? parseMacOsArch({
  String? unameMachine,
  String? procTranslated,
  String? platformVersion,
}) {
  // Under Rosetta 2 on Apple Silicon, uname -m reports x86_64 while
  // sysctl.proc_translated reports 1.
  if (procTranslated?.trim() == '1') {
    return TargetArch.arm64;
  }
  final machine = unameMachine?.trim().toLowerCase();
  if (machine == 'arm64' || machine == 'aarch64') return TargetArch.arm64;
  if (machine == 'x86_64' || machine == 'amd64') return TargetArch.x64;
  if (platformVersion != null) {
    return parseArchFromPlatformVersion(platformVersion);
  }
  return null;
}

TargetArch? parseWindowsArch(
  Map<String, String> env, {
  String? platformVersion,
}) {
  final raw =
      (_readEnv(env, 'PROCESSOR_ARCHITEW6432', ignoreCase: true) ??
              _readEnv(env, 'PROCESSOR_ARCHITECTURE', ignoreCase: true))
          ?.toUpperCase();
  if (raw == 'AMD64' || raw == 'X64') return TargetArch.x64;
  if (raw == 'ARM64') return TargetArch.arm64;
  if (platformVersion != null) {
    return parseArchFromPlatformVersion(platformVersion);
  }
  return null;
}

TargetOs detectCurrentOs() {
  if (Platform.isWindows) return TargetOs.windows;
  if (Platform.isLinux) return TargetOs.linux;
  if (Platform.isMacOS) return TargetOs.macos;
  throw MigrationException(
    'Unsupported operating system: ${Platform.operatingSystem}.',
  );
}

Future<TargetArch> detectCurrentArch(TargetOs os) async {
  TargetArch? arch;
  if (os == TargetOs.macos) {
    final translated = await _runStdout('sysctl', ['-in', 'sysctl.proc_translated']);
    final machine = await _runStdout('uname', ['-m']);
    arch = parseMacOsArch(
      unameMachine: machine,
      procTranslated: translated,
      platformVersion: Platform.version,
    );
  } else if (os == TargetOs.linux) {
    final machine = (await _runStdout('uname', ['-m']))?.trim().toLowerCase();
    if (machine == 'x86_64' || machine == 'amd64') {
      arch = TargetArch.x64;
    } else if (machine == 'aarch64' || machine == 'arm64') {
      arch = TargetArch.arm64;
    } else {
      arch = parseArchFromPlatformVersion(Platform.version);
    }
  } else {
    arch = parseWindowsArch(
      Platform.environment,
      platformVersion: Platform.version,
    );
  }

  if (arch == null) {
    throw const MigrationException('Could not detect CPU architecture.');
  }
  return arch;
}

Future<String?> _runStdout(String executable, List<String> args) async {
  try {
    final result = await Process.run(executable, args);
    if (result.exitCode == 0) {
      return result.stdout.toString();
    }
  } catch (_) {}
  return null;
}

String? _readEnv(
  Map<String, String> env,
  String key, {
  bool ignoreCase = false,
}) {
  String? raw;
  if (!ignoreCase) {
    raw = env[key];
  } else {
    final upper = key.toUpperCase();
    for (final entry in env.entries) {
      if (entry.key.toUpperCase() == upper) {
        raw = entry.value;
        break;
      }
    }
  }
  final trimmed = raw?.trim();
  return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
}

/// Resolves the permanent user-writable installation directory for NeoUMM.
String resolveInstallDir(TargetOs os, Map<String, String> env) {
  switch (os) {
    case TargetOs.windows:
      final localAppData = _readEnv(env, 'LOCALAPPDATA', ignoreCase: true);
      if (localAppData != null) {
        return p.windows.join(localAppData, 'NeoUMM');
      }
      final userProfile = _readEnv(env, 'USERPROFILE', ignoreCase: true);
      if (userProfile != null) {
        return p.windows.join(userProfile, 'NeoUMM');
      }
      throw const MigrationException(
        'Neither LOCALAPPDATA nor USERPROFILE is set.',
      );
    case TargetOs.linux:
      final xdgDataHome = _readEnv(env, 'XDG_DATA_HOME');
      if (xdgDataHome != null) {
        return p.posix.join(xdgDataHome, 'neoumm');
      }
      final home = _readEnv(env, 'HOME');
      if (home != null) {
        return p.posix.join(home, '.local', 'share', 'neoumm');
      }
      throw const MigrationException('Neither XDG_DATA_HOME nor HOME is set.');
    case TargetOs.macos:
      final home = _readEnv(env, 'HOME');
      if (home != null) {
        return p.posix.join(home, 'Library', 'Application Support', 'NeoUMM');
      }
      throw const MigrationException('HOME environment variable is not set.');
  }
}

/// Selects and validates the matching NeoUMM release asset for [os] and [arch].
ReleaseAsset selectReleaseAsset(
  Map<String, dynamic> releaseJson,
  TargetOs os,
  TargetArch arch,
) {
  final candidates = expectedAssetNames(os, arch);
  if (candidates.isEmpty) {
    throw MigrationException(
      'No NeoUMM installer available for ${os.name} (${arch.name}).',
    );
  }

  final assets = releaseJson['assets'];
  if (assets is! List) {
    throw const MigrationException('Release metadata is missing assets.');
  }

  String? targetName;
  Map<String, dynamic>? matched;
  for (final candidate in candidates) {
    for (final item in assets) {
      if (item is Map && item['name'] == candidate) {
        targetName = candidate;
        matched = item.cast<String, dynamic>();
        break;
      }
    }
    if (matched != null) break;
  }
  if (matched == null || targetName == null) {
    throw MigrationException(
      'Release asset "${candidates.first}" was not found.',
    );
  }

  final rawUrl = matched['browser_download_url'];
  final uri = rawUrl is String ? Uri.tryParse(rawUrl.trim()) : null;
  final isAllowedScheme =
      uri != null &&
      (uri.scheme == 'https' ||
          (uri.scheme == 'http' &&
              (uri.host == '127.0.0.1' || uri.host == 'localhost')));
  if (!isAllowedScheme || uri.host.isEmpty) {
    throw MigrationException('Invalid download URL for "$targetName".');
  }

  final digest = parseSha256Digest(matched['digest']);
  if (digest == null) {
    throw MigrationException(
      'Missing or malformed SHA-256 digest for "$targetName".',
    );
  }

  final tagName = (releaseJson['tag_name'] as String?)?.trim();
  final size = matched['size'];
  return ReleaseAsset(
    tagName: (tagName == null || tagName.isEmpty) ? 'latest' : tagName,
    name: targetName,
    downloadUrl: uri,
    expectedSha256: digest,
    size: size is int && size > 0 ? size : null,
  );
}

Future<Map<String, dynamic>> fetchLatestReleaseJson({
  Uri? releaseUri,
  HttpClient? httpClient,
}) async {
  final ownClient = httpClient == null;
  final client = httpClient ?? HttpClient();
  client.connectionTimeout = const Duration(seconds: 15);
  try {
    final request = await client
        .getUrl(releaseUri ?? Uri.parse(neoUmmLatestReleaseUrl))
        .timeout(const Duration(seconds: 15));
    request.headers.set(HttpHeaders.userAgentHeader, migratorUserAgent);
    request.headers.set(HttpHeaders.acceptHeader, 'application/vnd.github+json');

    final response = await request.close().timeout(const Duration(seconds: 15));
    final body = await response
        .transform(utf8.decoder)
        .join()
        .timeout(const Duration(seconds: 15));

    if (response.statusCode != HttpStatus.ok) {
      throw MigrationException(
        'GitHub API returned HTTP ${response.statusCode}.',
      );
    }

    final decoded = jsonDecode(body);
    if (decoded is! Map<String, dynamic>) {
      throw const MigrationException('Unexpected GitHub API response format.');
    }
    return decoded;
  } finally {
    if (ownClient) client.close(force: true);
  }
}

/// Downloads [asset] to a temporary file inside [installDir], verifies its
/// SHA-256 digest while streaming, sets executable permissions on POSIX, and
/// moves it into place at `<installDir>/<asset.name>`.
Future<File> downloadAndVerifyAsset({
  required ReleaseAsset asset,
  required String installDir,
  required TargetOs os,
  HttpClient? httpClient,
  void Function(int receivedBytes, int? totalBytes)? onProgress,
  void Function()? onVerifying,
}) async {
  await Directory(installDir).create(recursive: true);

  final tempFile = File(p.join(installDir, '.${asset.name}.download.$pid'));
  final targetFile = File(p.join(installDir, asset.name));

  final ownClient = httpClient == null;
  final client = httpClient ?? HttpClient();
  client.connectionTimeout = const Duration(seconds: 20);

  IOSink? fileSink;
  try {
    final request = await client
        .getUrl(asset.downloadUrl)
        .timeout(const Duration(seconds: 20));
    request.headers.set(HttpHeaders.userAgentHeader, migratorUserAgent);

    final response = await request.close().timeout(const Duration(seconds: 30));
    if (response.statusCode != HttpStatus.ok) {
      await response.drain<void>();
      throw MigrationException(
        'Download failed with HTTP ${response.statusCode}.',
      );
    }

    final totalBytes =
        response.contentLength > 0 ? response.contentLength : asset.size;

    Digest? computedDigest;
    final hashSink = sha256.startChunkedConversion(
      ChunkedConversionSink<Digest>.withCallback(
        (chunks) => computedDigest = chunks.single,
      ),
    );

    fileSink = tempFile.openWrite();
    var received = 0;
    onProgress?.call(0, totalBytes);

    await for (final chunk in response.timeout(const Duration(seconds: 60))) {
      fileSink.add(chunk);
      hashSink.add(chunk);
      received += chunk.length;
      onProgress?.call(received, totalBytes);
    }

    await fileSink.flush();
    await fileSink.close();
    fileSink = null;

    onVerifying?.call();
    hashSink.close();

    final actualSha256 = computedDigest?.toString().toLowerCase();
    if (actualSha256 == null || actualSha256 != asset.expectedSha256) {
      throw MigrationException(
        'SHA-256 checksum mismatch for "${asset.name}".',
      );
    }

    if (os == TargetOs.linux || os == TargetOs.macos) {
      final chmod = await Process.run('chmod', ['0755', tempFile.path]);
      if (chmod.exitCode != 0) {
        throw MigrationException(
          'Failed to mark "${asset.name}" executable (chmod exit ${chmod.exitCode}).',
        );
      }
    }

    return await tempFile.rename(targetFile.path);
  } catch (_) {
    try {
      await fileSink?.close();
    } catch (_) {}
    try {
      if (await tempFile.exists()) {
        await tempFile.delete();
      }
    } catch (_) {}
    rethrow;
  } finally {
    if (ownClient) client.close(force: true);
  }
}

/// Returns the Inno Setup uninstaller path beside [resolvedExecutable] on Windows.
String windowsUninstallerPath(String resolvedExecutable) {
  return p.windows.join(p.windows.dirname(resolvedExecutable), 'unins000.exe');
}

Future<void> triggerWindowsUninstallBestEffort(String resolvedExecutable) async {
  if (!Platform.isWindows) return;
  try {
    final uninstaller = File(windowsUninstallerPath(resolvedExecutable));
    if (await uninstaller.exists()) {
      await Process.start(
        uninstaller.path,
        const ['/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART'],
        mode: ProcessStartMode.detached,
      );
    }
  } catch (_) {
    // Best-effort cleanup; never block migration.
  }
}

Future<void> openExternalUrl(String url) async {
  try {
    if (Platform.isWindows) {
      await Process.start(
        'cmd',
        ['/c', 'start', '', url],
        mode: ProcessStartMode.detached,
      );
    } else if (Platform.isMacOS) {
      await Process.start('open', [url], mode: ProcessStartMode.detached);
    } else if (Platform.isLinux) {
      await Process.start('xdg-open', [url], mode: ProcessStartMode.detached);
    }
  } catch (_) {}
}

String formatBytes(int bytes) {
  const mb = 1024 * 1024;
  const kb = 1024;
  if (bytes >= mb) return '${(bytes / mb).toStringAsFixed(1)} MB';
  if (bytes >= kb) return '${(bytes / kb).toStringAsFixed(0)} KB';
  return '$bytes B';
}

/// Runs the full migration flow: fetch -> download & verify -> launch ->
/// Windows best-effort uninstall -> exit(0).
Future<void> runMigration({
  required void Function(MigrationProgress progress) onUpdate,
  Uri? releaseUri,
  void Function(int code)? exitProcess,
}) async {
  onUpdate(
    const MigrationProgress(
      phase: MigrationPhase.checking,
      message: 'Checking latest NeoUMM release…',
    ),
  );

  final os = detectCurrentOs();
  final arch = await detectCurrentArch(os);
  final installDir = resolveInstallDir(os, Platform.environment);

  final releaseJson = await fetchLatestReleaseJson(releaseUri: releaseUri);
  final asset = selectReleaseAsset(releaseJson, os, arch);

  final downloadDir =
      asset.isWindowsSetup ? Directory.systemTemp.path : installDir;
  var lastNotifyMs = 0;
  final downloadedFile = await downloadAndVerifyAsset(
    asset: asset,
    installDir: downloadDir,
    os: os,
    onProgress: (received, total) {
      final now = DateTime.now().millisecondsSinceEpoch;
      final done = total != null && received >= total;
      if (!done && now - lastNotifyMs < 60) return;
      lastNotifyMs = now;

      final fraction =
          (total != null && total > 0) ? (received / total).clamp(0.0, 1.0) : null;
      final sizeText = total != null
          ? '${formatBytes(received)} / ${formatBytes(total)}'
          : formatBytes(received);
      onUpdate(
        MigrationProgress(
          phase: MigrationPhase.downloading,
          message: 'Downloading NeoUMM ${asset.tagName} ($sizeText)…',
          fraction: fraction,
        ),
      );
    },
    onVerifying: () {
      onUpdate(
        const MigrationProgress(
          phase: MigrationPhase.verifying,
          message: 'Verifying SHA-256 checksum…',
        ),
      );
    },
  );

  if (asset.isWindowsSetup) {
    onUpdate(
      const MigrationProgress(
        phase: MigrationPhase.launching,
        message: 'Installing NeoUMM…',
      ),
    );
    try {
      final installResult = await Process.run(
        downloadedFile.path,
        const ['/S'],
      );
      if (installResult.exitCode != 0) {
        throw MigrationException(
          'NeoUMM installer failed (exit ${installResult.exitCode}).',
        );
      }
    } finally {
      try {
        if (await downloadedFile.exists()) {
          await downloadedFile.delete();
        }
      } catch (_) {}
    }

    // NSIS silent mode (/S) skips MUI_FINISHPAGE_RUN, so launch the installed binary directly.
    final installedExe = File(
      p.windows.join(installDir, windowsInstalledExecutableName),
    );
    if (await installedExe.exists()) {
      onUpdate(
        const MigrationProgress(
          phase: MigrationPhase.launching,
          message: 'Launching NeoUMM…',
        ),
      );
      await Process.start(
        installedExe.path,
        const [],
        workingDirectory: installDir,
        mode: ProcessStartMode.detached,
      );
    }
  } else {
    onUpdate(
      const MigrationProgress(
        phase: MigrationPhase.launching,
        message: 'Launching NeoUMM…',
      ),
    );

    await Process.start(
      downloadedFile.path,
      const [],
      workingDirectory: installDir,
      mode: ProcessStartMode.detached,
    );
  }

  await triggerWindowsUninstallBestEffort(Platform.resolvedExecutable);

  (exitProcess ?? exit)(0);
}
