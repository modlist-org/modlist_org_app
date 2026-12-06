import 'dart:io';

import 'package:flutter/material.dart';

import 'migrator.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const NeoUmmMigratorApp());
}

class NeoUmmMigratorApp extends StatelessWidget {
  const NeoUmmMigratorApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'NeoUMM Migrator',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF7C8CFF),
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
      ),
      home: const MigratorScreen(),
    );
  }
}

class MigratorScreen extends StatefulWidget {
  const MigratorScreen({super.key});

  @override
  State<MigratorScreen> createState() => _MigratorScreenState();
}

class _MigratorScreenState extends State<MigratorScreen> {
  MigrationProgress _progress = const MigrationProgress(
    phase: MigrationPhase.checking,
    message: 'Checking latest NeoUMM release…',
  );
  bool _running = false;

  @override
  void initState() {
    super.initState();
    _startMigration();
  }

  Future<void> _startMigration() async {
    if (_running) return;
    _running = true;
    try {
      await runMigration(
        onUpdate: (progress) {
          if (!mounted) return;
          setState(() => _progress = progress);
        },
      );
    } on MigrationException catch (e) {
      _setFailure(e.message);
    } on SocketException catch (e) {
      _setFailure('Network error: ${e.message}');
    } catch (e) {
      _setFailure(e.toString());
    } finally {
      _running = false;
    }
  }

  void _setFailure(String error) {
    if (!mounted) return;
    setState(() {
      _progress = MigrationProgress(
        phase: MigrationPhase.failed,
        message: 'Automatic migration failed.',
        error: error,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isFailed = _progress.phase == MigrationPhase.failed;

    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Migrating to NeoUMM',
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'modlist.org app has moved to NeoUMM. Downloading and launching the latest version.',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 24),
                Text(_progress.message, style: theme.textTheme.bodyMedium),
                const SizedBox(height: 12),
                if (!isFailed)
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: _progress.fraction,
                      minHeight: 6,
                    ),
                  ),
                if (isFailed && _progress.error != null) ...[
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.errorContainer.withValues(
                        alpha: 0.35,
                      ),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: SelectableText(
                      _progress.error!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onErrorContainer,
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: FilledButton.icon(
                      onPressed: _startMigration,
                      icon: const Icon(Icons.refresh, size: 18),
                      label: const Text('Retry'),
                    ),
                  ),
                ],
                const SizedBox(height: 24),
                Row(
                  children: [
                    Text(
                      'Manual download: ',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    TextButton(
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: () => openExternalUrl(neoUmmFallbackUrl),
                      child: const Text(neoUmmFallbackUrl),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
