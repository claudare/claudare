import 'dart:async';

import 'package:claudare_logging/claudare_logging.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show appFlavor;
import 'package:notes/application/notes_app_provider.dart';
import 'package:notes_app/notes_app.dart';
import 'package:notes/application/note_bootstrap.dart';
import 'package:notes/application/note_system.dart';
import 'package:notes/application/note_system_provider.dart';
import 'package:notes/application/note_sync_provider.dart';
import 'package:notes/application/note_bootstrap_provider.dart';
import 'package:notes/screens/home/home_screen.dart';
import 'package:notes/screens/loading_screen.dart';
import 'package:notes/screens/setup/device_setup.dart';
import 'package:notes/screens/setup/sync_setup.dart';
import 'package:support_directory/support_directory.dart';
import 'package:time_provider/time_provider.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();

  final bootstrap = NoteBootstrap(
    timeProvider: SystemTimeProvider(),
    logger: ConsoleLogger(name: 'notes', minimumLevel: LogLevel.debug),
  );
  runApp(
    MyApp(
      bootstrap: bootstrap,
      supportDirectory: PathProviderSupportDirectory(),
    ),
  );
}

class MyApp extends StatefulWidget {
  final NoteBootstrap bootstrap;
  final SupportDirectory supportDirectory;

  const MyApp({
    super.key,
    required this.bootstrap,
    required this.supportDirectory,
  });

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> with WidgetsBindingObserver {
  late Future<void> _initialization;
  NotesApp? _ready;
  NoteSystem? _system;
  bool _needsSyncSetup = false;
  bool _loading = true;

  // wierd but works.
  bool get _needsDeviceSetup =>
      !_system!.peering.isRemoved && _system!.peering.name.isEmpty;
  bool get _setupComplete => !_needsDeviceSetup && !_needsSyncSetup;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initialization = _initialize();
  }

  @override
  void didUpdateWidget(MyApp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.bootstrap, widget.bootstrap)) return;

    unawaited(_closeBootstrap(oldWidget.bootstrap));
    _ready = null;
    _system = null;
    _needsSyncSetup = false;
    _loading = true;
    _initialization = _initialize();
  }

  Future<void> _initialize() async {
    final bootstrap = widget.bootstrap;
    final filepath = await widget.supportDirectory.getFilePath('main.sqlite');
    final system = await bootstrap.initializeSystem(dbFilepath: filepath);
    if (!mounted || !identical(bootstrap, widget.bootstrap)) return;
    _system = system;
    _needsSyncSetup = _needsDeviceSetup;
    if (_setupComplete) {
      await _openApplication();
    }
  }

  Future<void> _openApplication() async {
    final bootstrap = widget.bootstrap;
    final ready = await bootstrap.initialize(system: _system!);
    if (mounted && identical(bootstrap, widget.bootstrap)) _ready = ready;
  }

  void _onReady() {
    if (!mounted) return;
    setState(() => _loading = false);
  }

  void _advanceSetup() {
    setState(() {
      if (_setupComplete) {
        _loading = true;
        _initialization = _openApplication();
      }
    });
  }

  Future<void> _closeBootstrap(NoteBootstrap bootstrap) async {
    try {
      await bootstrap.close();
    } catch (error, stackTrace) {
      bootstrap.logger.error('Failed to close Notes', error, stackTrace);
    }
  }

  Future<void> _restartSync() async {
    final bootstrap = widget.bootstrap;
    try {
      await bootstrap.restartSync();
    } finally {
      if (mounted && identical(bootstrap, widget.bootstrap)) setState(() {});
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.detached) {
      unawaited(_closeBootstrap(widget.bootstrap));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_closeBootstrap(widget.bootstrap));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ready = _ready;
    final app = NoteBootstrapProvider(
      bootstrap: widget.bootstrap,
      supportDirectory: widget.supportDirectory,
      child: MaterialApp(
        title: appFlavor == 'nightly' ? 'Notes (Nightly)' : 'Notes (Dev)',
        theme: ThemeData(
          primarySwatch: Colors.blue,
          visualDensity: VisualDensity.adaptivePlatformDensity,
        ),
        debugShowCheckedModeBanner: false,
        home: _loading
            ? LoadingScreen(
                key: ValueKey(_initialization),
                initialization: _initialization,
                logger: widget.bootstrap.logger,
                onReady: _onReady,
              )
            : _needsDeviceSetup
            ? DeviceSetup(peering: _system!.peering, onSaved: _advanceSetup)
            : _needsSyncSetup
            ? SyncSetup(
                peering: _system!.peering,
                onSaved: () {
                  _needsSyncSetup = false;
                  _advanceSetup();
                },
              )
            : const HomeScreen(),
      ),
    );
    if (ready == null) return app;
    return NotesAppProvider(
      application: ready,
      // TODO: this is a bit redundant...
      // Probably, each dep needs to be its own provider.
      child: NoteSystemProvider(
        system: _system!,
        child: NoteSyncProvider(
          restartSync: _restartSync,
          coordinator: widget.bootstrap.syncCoordinator,
          child: app,
        ),
      ),
    );
  }
}
