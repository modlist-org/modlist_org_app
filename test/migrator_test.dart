import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modlist_org_app/migrator.dart';
import 'package:path/path.dart' as p;

void main() {
  group('OS/arch detection and asset selection', () {
    final validDigest = 'sha256:${'a' * 64}';
    final sampleRelease = <String, dynamic>{
      'tag_name': 'v26.0.2',
      'assets': [
        {
          'name': 'neoumm-installer-windows-x64.exe',
          'browser_download_url':
              'https://github.com/modlist-org/NeoUMM/releases/download/v26.0.2/neoumm-installer-windows-x64.exe',
          'digest': validDigest,
          'size': 55673856,
        },
        {
          'name': 'neoumm-installer-linux-x64',
          'browser_download_url':
              'https://github.com/modlist-org/NeoUMM/releases/download/v26.0.2/neoumm-installer-linux-x64',
          'digest': validDigest,
          'size': 66993528,
        },
        {
          'name': 'neoumm-installer-macos-arm64',
          'browser_download_url':
              'https://github.com/modlist-org/NeoUMM/releases/download/v26.0.2/neoumm-installer-macos-arm64',
          'digest': validDigest,
          'size': 56454112,
        },
        {
          'name': 'neoumm-installer-macos-x64',
          'browser_download_url':
              'https://github.com/modlist-org/NeoUMM/releases/download/v26.0.2/neoumm-installer-macos-x64',
          'digest': validDigest,
          'size': 57961640,
        },
      ],
    };

    test('selects expected asset for every supported OS/arch', () {
      final winFallback = selectReleaseAsset(
        sampleRelease,
        TargetOs.windows,
        TargetArch.x64,
      );
      expect(winFallback.name, 'neoumm-installer-windows-x64.exe');
      expect(winFallback.isWindowsSetup, isFalse);

      expect(
        selectReleaseAsset(sampleRelease, TargetOs.linux, TargetArch.x64).name,
        'neoumm-installer-linux-x64',
      );
      expect(
        selectReleaseAsset(sampleRelease, TargetOs.macos, TargetArch.arm64).name,
        'neoumm-installer-macos-arm64',
      );
      expect(
        selectReleaseAsset(sampleRelease, TargetOs.macos, TargetArch.x64).name,
        'neoumm-installer-macos-x64',
      );
    });

    test('prefers NeoUMM-Setup-windows-x64.exe over portable exe on Windows', () {
      final releaseWithSetup = <String, dynamic>{
        'tag_name': 'v26.0.3',
        'assets': [
          ...(sampleRelease['assets'] as List),
          {
            'name': 'NeoUMM-Setup-windows-x64.exe',
            'browser_download_url':
                'https://github.com/modlist-org/NeoUMM/releases/download/v26.0.3/NeoUMM-Setup-windows-x64.exe',
            'digest': validDigest,
            'size': 56000000,
          },
        ],
      };

      final selected = selectReleaseAsset(
        releaseWithSetup,
        TargetOs.windows,
        TargetArch.x64,
      );
      expect(selected.name, 'NeoUMM-Setup-windows-x64.exe');
      expect(selected.isWindowsSetup, isTrue);
    });

    test('rejects unsupported OS/arch combinations', () {
      expect(
        () => selectReleaseAsset(sampleRelease, TargetOs.linux, TargetArch.arm64),
        throwsA(isA<MigrationException>()),
      );
      expect(
        () =>
            selectReleaseAsset(sampleRelease, TargetOs.windows, TargetArch.arm64),
        throwsA(isA<MigrationException>()),
      );
    });

    test('detects macOS arm64 under Rosetta 2 and native x64/arm64', () {
      expect(
        parseMacOsArch(unameMachine: 'x86_64', procTranslated: '1\n'),
        TargetArch.arm64,
      );
      expect(
        parseMacOsArch(unameMachine: 'arm64\n', procTranslated: '0\n'),
        TargetArch.arm64,
      );
      expect(
        parseMacOsArch(unameMachine: 'x86_64\n', procTranslated: '0\n'),
        TargetArch.x64,
      );
      expect(
        parseMacOsArch(platformVersion: '3.12.2 (stable) on "macos_arm64"'),
        TargetArch.arm64,
      );
    });

    test('throws when expected asset is missing from release', () {
      expect(
        () => selectReleaseAsset(
          {'tag_name': 'v26.0.2', 'assets': []},
          TargetOs.linux,
          TargetArch.x64,
        ),
        throwsA(isA<MigrationException>()),
      );
    });
  });

  group('SHA-256 digest parsing and verification', () {
    test('parses valid digests and rejects missing or malformed ones', () {
      final upperHex = 'ABCDEF0123456789' * 4;
      expect(parseSha256Digest('sha256:$upperHex'), upperHex.toLowerCase());
      expect(parseSha256Digest('SHA256:$upperHex'), upperHex.toLowerCase());
      expect(parseSha256Digest(null), isNull);
      expect(parseSha256Digest(''), isNull);
      expect(parseSha256Digest('md5:${'a' * 32}'), isNull);
      expect(parseSha256Digest('sha256:short'), isNull);
      expect(parseSha256Digest('sha256:${'z' * 64}'), isNull);
    });

    test('selectReleaseAsset fails when digest is missing or malformed', () {
      final releaseMissingDigest = <String, dynamic>{
        'tag_name': 'v26.0.2',
        'assets': [
          {
            'name': 'neoumm-installer-linux-x64',
            'browser_download_url':
                'https://github.com/modlist-org/NeoUMM/releases/download/v26.0.2/neoumm-installer-linux-x64',
          },
        ],
      };
      expect(
        () => selectReleaseAsset(
          releaseMissingDigest,
          TargetOs.linux,
          TargetArch.x64,
        ),
        throwsA(isA<MigrationException>()),
      );

      final releaseBadDigest = <String, dynamic>{
        'tag_name': 'v26.0.2',
        'assets': [
          {
            'name': 'neoumm-installer-linux-x64',
            'browser_download_url':
                'https://github.com/modlist-org/NeoUMM/releases/download/v26.0.2/neoumm-installer-linux-x64',
            'digest': 'sha256:not-a-valid-hash',
          },
        ],
      };
      expect(
        () =>
            selectReleaseAsset(releaseBadDigest, TargetOs.linux, TargetArch.x64),
        throwsA(isA<MigrationException>()),
      );
    });

    test('downloads, verifies SHA-256, chmods +x, and moves into target dir', () async {
      final payload = utf8.encode('#!/bin/sh\necho ok\n');
      final expectedHash = sha256.convert(payload).toString();

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) {
        req.response.contentLength = payload.length;
        req.response.add(payload);
        req.response.close();
      });

      final tempRoot = await Directory.systemTemp.createTemp('neoumm_test_');
      addTearDown(() => tempRoot.delete(recursive: true));

      final asset = ReleaseAsset(
        tagName: 'v26.0.2',
        name: 'neoumm-installer-linux-x64',
        downloadUrl: Uri.parse('http://127.0.0.1:${server.port}/installer'),
        expectedSha256: expectedHash,
        size: payload.length,
      );

      var lastReceived = 0;
      final installed = await downloadAndVerifyAsset(
        asset: asset,
        installDir: tempRoot.path,
        os: TargetOs.linux,
        onProgress: (received, _) => lastReceived = received,
      );

      expect(installed.path, p.join(tempRoot.path, 'neoumm-installer-linux-x64'));
      expect(await installed.readAsBytes(), payload);
      expect(lastReceived, payload.length);
      expect(await tempRoot.list().length, 1);

      if (!Platform.isWindows) {
        final mode = (await installed.stat()).mode & 0x1ff;
        expect(mode & 0x49, isNonZero); // executable bits set
      }
    });

    test('deletes temp file and throws on SHA-256 mismatch', () async {
      final payload = utf8.encode('corrupted payload');
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) {
        req.response.add(payload);
        req.response.close();
      });

      final tempRoot = await Directory.systemTemp.createTemp('neoumm_bad_');
      addTearDown(() => tempRoot.delete(recursive: true));

      final asset = ReleaseAsset(
        tagName: 'v26.0.2',
        name: 'neoumm-installer-linux-x64',
        downloadUrl: Uri.parse('http://127.0.0.1:${server.port}/installer'),
        expectedSha256: '0' * 64,
      );

      await expectLater(
        downloadAndVerifyAsset(
          asset: asset,
          installDir: tempRoot.path,
          os: TargetOs.linux,
        ),
        throwsA(isA<MigrationException>()),
      );

      // Temp file and target file must not exist after mismatch.
      expect(await tempRoot.list().toList(), isEmpty);
    });
  });

  group('Install path resolution', () {
    test('resolves Windows LOCALAPPDATA and USERPROFILE fallback', () {
      expect(
        resolveInstallDir(TargetOs.windows, {
          'LOCALAPPDATA': r'C:\Users\alice\AppData\Local',
          'USERPROFILE': r'C:\Users\alice',
        }),
        r'C:\Users\alice\AppData\Local\NeoUMM',
      );
      expect(
        resolveInstallDir(TargetOs.windows, {
          'LocalAppData': '',
          'UserProfile': r'C:\Users\alice',
        }),
        r'C:\Users\alice\NeoUMM',
      );
      expect(
        () => resolveInstallDir(TargetOs.windows, {}),
        throwsA(isA<MigrationException>()),
      );
    });

    test('resolves Linux XDG_DATA_HOME and HOME fallback', () {
      expect(
        resolveInstallDir(TargetOs.linux, {
          'XDG_DATA_HOME': '/custom/data',
          'HOME': '/home/alice',
        }),
        '/custom/data/neoumm',
      );
      expect(
        resolveInstallDir(TargetOs.linux, {
          'XDG_DATA_HOME': '   ',
          'HOME': '/home/alice',
        }),
        '/home/alice/.local/share/neoumm',
      );
      expect(
        () => resolveInstallDir(TargetOs.linux, {}),
        throwsA(isA<MigrationException>()),
      );
    });

    test('resolves macOS Application Support directory', () {
      expect(
        resolveInstallDir(TargetOs.macos, {'HOME': '/Users/alice'}),
        '/Users/alice/Library/Application Support/NeoUMM',
      );
      expect(
        () => resolveInstallDir(TargetOs.macos, {}),
        throwsA(isA<MigrationException>()),
      );
    });

    test('locates Windows unins000.exe beside resolved executable', () {
      expect(
        windowsUninstallerPath(r'C:\Program Files\modlist.org\modlist_org_app.exe'),
        r'C:\Program Files\modlist.org\unins000.exe',
      );
    });
  });

  group('GitHub release metadata fetch', () {
    test('sends User-Agent and GitHub Accept header and parses JSON', () async {
      String? gotUserAgent;
      String? gotAccept;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) {
        gotUserAgent = req.headers.value(HttpHeaders.userAgentHeader);
        gotAccept = req.headers.value(HttpHeaders.acceptHeader);
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({'tag_name': 'v26.0.2', 'assets': []}));
        req.response.close();
      });

      final json = await fetchLatestReleaseJson(
        releaseUri: Uri.parse('http://127.0.0.1:${server.port}/latest'),
      );
      expect(json['tag_name'], 'v26.0.2');
      expect(gotUserAgent, migratorUserAgent);
      expect(gotAccept, 'application/vnd.github+json');
    });
  });
}
