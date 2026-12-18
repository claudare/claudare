import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:claudare_crypto/crypto.dart';
import 'package:common/common.dart';
import 'package:stream_channel/stream_channel.dart';

import 'peering.dart';

/// A message exchanged by the peering protocol.
sealed class PeeringReplicationMessage {}

/// A complete peering snapshot.
final class PeeringReplicationMessageState extends PeeringReplicationMessage {
  final PeeringState state;

  PeeringReplicationMessageState(this.state);
}

/// Encodes and decodes peering messages as UTF-8 JSON.
class PeeringReplicationMessageCodec {
  const PeeringReplicationMessageCodec();

  Uint8List encode(PeeringReplicationMessage message) => switch (message) {
    PeeringReplicationMessageState(:final state) => JsonConverter.encode({
      'type': 'state',
      'state': base64Encode(state.toBytes()),
    }),
  };

  PeeringReplicationMessage decode(Uint8List bytes) =>
      switch (JsonConverter.decode<Object?>(bytes)) {
        {'type': 'state', 'state': final String snapshot} =>
          PeeringReplicationMessageState(
            PeeringState.fromBytes(base64Decode(snapshot)),
          ),
        _ => throw const FormatException('Invalid peering replication message'),
      };
}

/// Exchanges snapshots with one admitted peer on a single protocol channel.
class PeeringReplicationSession {
  static const _codec = PeeringReplicationMessageCodec();

  final Peering _peering;
  final PublicKey _peer;
  final StreamChannel<Uint8List> _channel;
  final _done = Completer<void>();
  StreamSubscription<Uint8List>? _data;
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
      final data = _data = _channel.stream.listen(
        null,
        onError: _fail,
        onDone: () => unawaited(close()),
      );
      // this is a cool trick!
      data.onData((bytes) {
        if (_closed) return;
        data.pause(_receive(bytes).catchError(_fail));
      });
      _send(_peering.getReplicationData());
    } catch (error, stack) {
      _fail(error, stack);
    }
    return _done.future;
  }

  Future<void> _receive(Uint8List bytes) async {
    switch (_codec.decode(bytes)) {
      case PeeringReplicationMessageState(:final state):
        await _peering.mergeReplicationData(state, source: _peer);
    }
  }

  /// Forwards a committed change unless this peer supplied it.
  void forward(PublicKey source) {
    if (_started && !_closed && source != _peer) {
      _send(_peering.getReplicationData());
    }
  }

  void _send(PeeringState state) {
    try {
      _channel.sink.add(_codec.encode(PeeringReplicationMessageState(state)));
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
          Future<void>.sync(() async => _data?.cancel()),
        ]);
        if (!_done.isCompleted) _done.complete();
      } catch (error, stack) {
        if (!_done.isCompleted) _done.completeError(error, stack);
      }
    });
  }
}
