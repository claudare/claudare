import 'package:flutter/material.dart';
import 'package:notes/application/notes_app_provider.dart';
import 'package:notes/application/note_system_provider.dart';
import 'package:notes/screens/settings/devices_screen.dart';
import 'package:notes/screens/settings/system_settings_screen.dart';
import 'package:notes/screens/settings/transports_screen.dart';
import 'package:notes_app/notes_app.dart';

/// Displays note statistics and settings menus.
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final application = NotesAppProvider.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        children: [
          FutureBuilder<StatisticsModel>(
            key: ValueKey(application),
            future: application.query.statistics(),
            builder: (context, snapshot) {
              final count = snapshot.connectionState != ConnectionState.done
                  ? 'Loading…'
                  : snapshot.hasError
                  ? 'Could not load settings'
                  : snapshot.data!.activeCount.toString();
              return ListTile(
                leading: const Icon(Icons.note),
                title: const Text('Active Note Count'),
                subtitle: Text(count),
              );
            },
          ),
          ListTile(
            leading: const Icon(Icons.devices),
            title: const Text('Devices'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (context) => DevicesScreen(
                  peering: NoteSystemProvider.of(context).peering,
                ),
              ),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.dns),
            title: const Text('Transports'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (context) => TransportsScreen(
                  peering: NoteSystemProvider.of(context).peering,
                ),
              ),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.build),
            title: const Text('System'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (context) => const SystemSettingsScreen(),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
