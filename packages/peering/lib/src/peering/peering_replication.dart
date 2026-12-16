import 'dart:async';
import 'dart:convert';

import 'package:claudare_crypto/crypto.dart';
import 'package:stream_channel/stream_channel.dart';

import 'peering.dart';

typedef PeeringReplicationChannel = StreamChannel<PeeringReplicationMessage>;

/// A message exchanged by the peering protocol.
sealed class PeeringReplicationMessage {}

/// A complete peering snapshot.
final class PeeringReplicationMessageState extends PeeringReplicationMessage {
  final PeeringState state;

  PeeringReplicationMessageState(this.state);
}

/// Encodes peering messages as JSON strings.
class PeeringReplicationMessageCodec
    extends Codec<PeeringReplicationMessage, String> {
  const PeeringReplicationMessageCodec();

  @override
  Converter<String, PeeringReplicationMessage> get decoder => const _Decoder();

  @override
  Converter<PeeringReplicationMessage, String> get encoder => const _Encoder();
}

class _Encoder extends Converter<PeeringReplicationMessage, String> {
  const _Encoder();

  @override
  String convert(PeeringReplicationMessage input) => switch (input) {
    PeeringReplicationMessageState(:final state) => jsonEncode({
      'type': 'state',
      'state': base64Encode(state.toBytes()),
    }),
  };

  @override
  Stream<String> bind(Stream<PeeringReplicationMessage> stream) =>
      stream.map(convert);
}

class _Decoder extends Converter<String, PeeringReplicationMessage> {
  const _Decoder();

  @override
  PeeringReplicationMessage convert(String input) =>
      switch (jsonDecode(input)) {
        {'type': 'state', 'state': final String snapshot} =>
          PeeringReplicationMessageState(
            PeeringState.fromBytes(base64Decode(snapshot)),
          ),
        _ => throw const FormatException('Invalid peering replication message'),
      };

  @override
  Stream<PeeringReplicationMessage> bind(Stream<String> stream) =>
      stream.map(convert);
}

/// Exchanges snapshots with one admitted peer on a single protocol channel.
class PeeringReplicationSession {
  final Peering _peering;
  final PublicKey _peer;
  final PeeringReplicationChannel _channel;
  final _done = Completer<void>();
  StreamSubscription<void>? _messages;
  Future<void>? _closing;
  bool _started = false;
  bool _closed = false;

  PeeringReplicationSession({
    required this._peering,
    required this._peer,
    required this._channel,
  });

  /// Sends the initial snapshot and receives snapshots until the channel ends.
  Future<void> run() {
    if (_started || _closed) {
      throw StateError('Peering replication session cannot be started again');
    }
    _started = true;
    try {
      unawaited(_channel.sink.done.then<void>((_) => close(), onError: _fail));
      _messages = _channel.stream
          .asyncMap(_receive)
          .listen(null, onError: _fail, onDone: () => unawaited(close()));
      _send(_peering.getReplicationData());
    } catch (error, stack) {
      _fail(error, stack);
    }
    return _done.future;
  }

  Future<void> _receive(PeeringReplicationMessage message) => switch (message) {
    PeeringReplicationMessageState(:final state) =>
      _peering.mergeReplicationData(state, source: _peer),
  };

  /// Forwards a committed change unless this peer supplied it.
  void forward(PublicKey source) {
    if (_started && !_closed && source != _peer) {
      _send(_peering.getReplicationData());
    }
  }

  void _send(PeeringState state) {
    try {
      _channel.sink.add(PeeringReplicationMessageState(state));
    } catch (error, stack) {
      _fail(error, stack);
    }
  }

  void _fail(Object error, StackTrace stack) {
    if (_closed) return;
    _done.completeError(error, stack);
    unawaited(close());
  }

  /// Stops the session. Failures are reported through [run].
  Future<void> close() {
    _closed = true;
    return _closing ??= Future<void>.microtask(() async {
      try {
        await Future.wait([
          Future<void>.sync(_channel.sink.close),
          Future<void>.sync(() async => _messages?.cancel()),
        ]);
        if (!_done.isCompleted) _done.complete();
      } catch (error, stack) {
        if (!_done.isCompleted) _done.completeError(error, stack);
      }
    });
  }
}
