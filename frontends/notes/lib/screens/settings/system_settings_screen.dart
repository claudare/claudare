import 'dart:async';

import 'package:flutter/material.dart';
import 'package:notes/application/app_version.dart';
import 'package:notes/application/note_bootstrap_provider.dart';
import 'package:notes/application/note_system.dart';
import 'package:notes/application/note_system_provider.dart';
import 'package:notes/screens/confirm_database_reset.dart';
import 'package:support_directory/support_directory.dart';

/// Displays diagnostics and database controls.
class SystemSettingsScreen extends StatelessWidget {
  const SystemSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final system = NoteSystemProvider.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('System')),
      body: _SettingsBody(
        key: ValueKey(system),
        system: system,
        supportDirectory: NoteBootstrapProvider.of(context).supportDirectory,
      ),
    );
  }
}

class _SettingsBody extends StatefulWidget {
  final NoteSystem system;
  final SupportDirectory supportDirectory;

  const _SettingsBody({
    super.key,
    required this.system,
    required this.supportDirectory,
  });

  @override
  State<_SettingsBody> createState() => _SettingsBodyState();
}

class _SettingsBodyState extends State<_SettingsBody> {
  late Future<_SettingsData> _data = _load();
  late Future<String> _supportPath = _loadSupportPath();

  Future<String> _loadSupportPath() async =>
      (await widget.supportDirectory.getDirectory()).path;

  Future<_SettingsData> _load() => _SettingsData.load(widget.system);

  @override
  void didUpdateWidget(_SettingsBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    _data = _load();
    if (widget.supportDirectory != oldWidget.supportDirectory) {
      _supportPath = _loadSupportPath();
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<_SettingsData>(
    future: _data,
    builder: (context, snapshot) {
      String display(String? value) {
        if (snapshot.connectionState != ConnectionState.done) {
          return 'Loading…';
        }
        if (snapshot.hasError) return 'Could not load settings';
        return value ?? 'Not configured';
      }

      final data = snapshot.data;
      return ListView(
        children: [
          ListTile(
            leading: const Icon(Icons.event),
            title: const Text('Event Count'),
            subtitle: Text(display(data?.eventCount.toString())),
          ),
          ListTile(
            leading: const Icon(Icons.terminal),
            title: const Text('Command Count'),
            subtitle: Text(display(data?.commandCount.toString())),
          ),
          FutureBuilder<String>(
            future: _supportPath,
            builder: (context, snapshot) => ListTile(
              leading: const Icon(Icons.folder_outlined),
              title: const Text('Support directory'),
              subtitle: SelectableText(
                snapshot.connectionState != ConnectionState.done
                    ? 'Loading…'
                    : snapshot.hasError
                    ? 'Could not load support directory'
                    : snapshot.data!,
              ),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.delete_forever),
            title: const Text('Reset database'),
            onTap: () => confirmDatabaseReset(context),
          ),
          ListTile(
            leading: const Icon(Icons.info_outline),
            title: const Text('App version'),
            subtitle: SelectableText(appVersionLabel()),
          ),
        ],
      );
    },
  );
}

class _SettingsData {
  final int eventCount;
  final int commandCount;

  const _SettingsData({required this.eventCount, required this.commandCount});

  static Future<_SettingsData> load(NoteSystem system) async {
    final storeState = await system.eventStore.getState();
    return _SettingsData(
      eventCount: storeState.lastEventLogPosition + 1,
      commandCount: storeState.lastCommandLogPosition + 1,
    );
  }
}
