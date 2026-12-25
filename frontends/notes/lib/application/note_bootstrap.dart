import 'dart:async';

import 'package:claudare_logging/claudare_logging.dart';
import 'package:cqrs/cqrs.dart';
import 'package:id_generator/id_generator.dart';
import 'package:isolate_sqlite/isolate_sqlite.dart';
import 'package:fts/fts.dart';
import 'package:notes_app/notes_app.dart';
import 'package:peering/peering.dart';
import 'package:notes/application/note_system.dart';
import 'package:sync/sync.dart';
import 'package:time_provider/time_provider.dart';
import 'package:transport/transport.dart';
import 'package:transport_proxy/transport_proxy.dart';

/// Creates a fresh transport for the saved Notes configuration.
/// Used for test dependency injection.
typedef NoteTransportFactory = Transport Function(ProxyTransportConfig config);

/// Owns the Notes database, connectivity and replication lifetimes.
class NoteBootstrap {
  final Logger logger;
  final TimeProvider timeProvider;
  final IsolateSqlite _sqlite;
  final NoteTransportFactory _createTransport;
  NotesApp? _application;
  Connectivity? _connectivity;
  SyncCoordinator? _syncCoordinator;

  /// Connection status is available once Notes has initialized.
  Connectivity? get connectivity => _connectivity;

  Future<NoteSystem>? _systemInitialization;
  Future<NotesApp>? _initialization;
  Future<void>? _closing;
  bool _opened = false;

  NoteBootstrap({
    required this.logger,
    required this.timeProvider,
    IsolateSqlite? sqlite,
    NoteTransportFactory? createTransport,
  }) : _sqlite = sqlite ?? IsolateSqlite(),
       _createTransport = createTransport ?? _proxyFactory(logger);

  static NoteTransportFactory _proxyFactory(Logger logger) {
    final ids = IdGeneratorRandom();
    return (config) =>
        ProxyTransport(config: config, logger: logger, idGenerator: ids);
  }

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
      final peeringStore = SqlitePeeringStore(_sqlite);
      await peeringStore.migrate();
      final peering = await Peering.create(peeringStore, identity.publicKey);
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
    if (_closing == null) _startSync(system);
    return application;
  }

  Future<void> _observeProjections(NotesApp application) async {
    try {
      await application.projectionsDone;
    } on Exception catch (error, stackTrace) {
      logger.error('Search projection failed', error, stackTrace);
    }
  }

  void _startSync(NoteSystem system) {
    final connectivity = _connectivity = Connectivity(
      timeProvider: timeProvider,
      peering: system.peering,
      createTransport: () {
        final config = system.peering.proxyConfig;
        return config == null ? null : _createTransport(config);
      },
      logger: logger,
    );
    final coordinator = _syncCoordinator = SyncCoordinator(
      connectivity: connectivity,
      eventStore: system.eventStore,
      logger: logger,
    );
    coordinator.start();
    connectivity.start();
  }

  Future<void> _closeDatabase() async {
    if (!_opened) return;
    _opened = false;
    await _sqlite.close();
  }

  /// Closes SQLite after any initialization in progress has settled.
  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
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
      await _connectivity?.close();
      await _closeDatabase();
    }
  }
}
