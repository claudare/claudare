import 'dart:async';

import 'package:claudare_logging/claudare_logging.dart';
import 'package:cqrs/cqrs.dart';
import 'package:id_generator/id_generator.dart';
import 'package:isolate_sqlite/isolate_sqlite.dart';
import 'package:ess/ess.dart' show SqliteEventLog;
import 'package:fts/fts.dart';
import 'package:notes_app/notes_app.dart';
import 'package:peering/peering.dart';
import 'package:notes/application/note_system.dart';
import 'package:sync/sync.dart';
import 'package:time_provider/time_provider.dart';
import 'package:transport/transport.dart';
import 'package:transport_proxy/transport_proxy.dart';

/// Creates a fresh transport for the saved Notes configuration.
typedef NoteTransportFactory = Transport Function({
  required String url,
  required String actor,
  required String group,
});

/// Owns the Notes database and optional background sync lifetime.
class NoteBootstrap {
  final Logger logger;
  final TimeProvider timeProvider;
  final IsolateSqlite _sqlite;
  final NoteTransportFactory? _createTransport;
  NotesApp? _application;
  SyncCoordinator? _syncCoordinator;
  String _syncUnavailableReason = 'Disabled';
  NoteSystem? _syncSystem;
  int _syncGeneration = 0;

  /// The current coordinator, when sync is enabled and configured.
  SyncCoordinator? get syncCoordinator => _syncCoordinator;

  /// Explains why there is no current coordinator.
  String get syncUnavailableReason => _syncUnavailableReason;

  Future<NoteSystem>? _systemInitialization;
  Future<NotesApp>? _initialization;
  Future<void>? _closing;
  bool _opened = false;

  NoteBootstrap({
    required this.logger,
    required this.timeProvider,
    IsolateSqlite? sqlite,
    this._createTransport,
  }) : _sqlite = sqlite ?? IsolateSqlite();

  /// Opens and migrates all stores in [dbFilepath] once.
  Future<NoteSystem> initializeSystem({required String dbFilepath}) {
    if (_closing != null) throw StateError('Notes bootstrap is closed');
    return _systemInitialization ??= _initializeSystem(dbFilepath);
  }

  Future<NoteSystem> _initializeSystem(String filepath) async {
    try {
      await _sqlite.open(filepath);
      _opened = true;
      final identity = await SqliteIdentityStore(_sqlite).getOrDefault();
      final log = SqliteEventLog(_sqlite);
      await log.migrate();
      final peering = Peering(eventLog: log, actor: identity.publicKey);
      await peering.init();
      final eventStore = SqliteEventStore(_sqlite);
      await eventStore.migrate();
      return NoteSystem(
        identity: identity,
        peering: peering,
        eventStore: eventStore,
      );
    } catch (error, stackTrace) {
      try {
        await _closeDatabase();
      } catch (closeError, closeStackTrace) {
        logger.error(
          'Failed to close the database after initialization failed',
          closeError,
          closeStackTrace,
        );
      }
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  /// Creates Notes over the migrated [system] after device setup.
  Future<NotesApp> initialize({required NoteSystem system}) {
    if (_closing != null) throw StateError('Notes bootstrap is closed');
    return _initialization ??= _initialize(system);
  }

  Future<NotesApp> _initialize(NoteSystem system) async {
    final runtime = CqrsRuntime(
      idGenerator: IdGeneratorRandom(),
      eventStore: system.eventStore,
      actor: system.identity.publicKey.toString(),
      timeProvider: timeProvider,
    );
    final application = NotesApp(
      cqrsRuntime: runtime,
      fts: MemoryFts(),
      logger: logger,
    );
    _application = application;
    application.startProjections().ignore();
    unawaited(_observeProjections(application));
    _syncSystem = system;
    if (_closing == null) await _reloadSync(system);
    return application;
  }

  Future<void> _observeProjections(NotesApp application) async {
    try {
      await application.projectionsDone;
    } on Exception catch (error, stackTrace) {
      logger.error('Search projection failed', error, stackTrace);
    }
  }

  /// Applies saved transport settings without waiting for network connectivity.
  Future<void> restartSync() {
    if (_closing != null) throw StateError('Notes bootstrap is closed');
    final system = _syncSystem;
    if (system == null) {
      throw StateError('Notes has not been initialized');
    }
    return _reloadSync(system);
  }

  Future<void> _reloadSync(NoteSystem system) async {
    final actor = system.identity.publicKey.toString();
    final generation = ++_syncGeneration;
    final config = (await system.peering.transport).proxyConfig();
    final url = config.url;
    final group = config.group;
    if (_closing != null || generation != _syncGeneration) return;
    final previous = _syncCoordinator;
    _syncCoordinator = null;
    await previous?.close();
    if (_closing != null || generation != _syncGeneration) return;
    if (!config.isDefined) {
      _syncUnavailableReason = 'Disabled';
      return;
    }
    final uri = Uri.tryParse(url);
    if (uri == null ||
        (uri.scheme != 'ws' && uri.scheme != 'wss') ||
        uri.host.isEmpty ||
        group.trim().isEmpty) {
      _syncUnavailableReason = 'Not configured';
      return;
    }
    final ids = IdGeneratorRandom();
    final coordinator = _syncCoordinator = SyncCoordinator(
      timeProvider: timeProvider,
      eventStore: system.eventStore,
      peering: system.peering,
      createTransport: () =>
          _createTransport?.call(url: url, actor: actor, group: group) ??
          ProxyTransport(
            baseUrl: url,
            thisActor: actor,
            group: group,
            logger: logger,
            idGenerator: ids,
            timeProvider: timeProvider,
          ),
      logger: logger,
    );
    coordinator.start();
  }

  Future<void> _closeDatabase() async {
    if (!_opened) return;
    _opened = false;
    await _sqlite.close();
  }

  /// Closes SQLite after any initialization in progress has settled.
  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    _syncGeneration++;
    try {
      final systemInitialization = _systemInitialization;
      if (systemInitialization != null) {
        try {
          await systemInitialization;
        } catch (_) {
          // System initialization already attempted cleanup.
        }
      }
      final initialization = _initialization;
      if (initialization != null) {
        try {
          await initialization;
        } catch (_) {
          // Application initialization reports its error to the caller.
        }
      }
      await _application?.stopProjections();
    } finally {
      await _syncCoordinator?.close();
      await _closeDatabase();
    }
  }
}
