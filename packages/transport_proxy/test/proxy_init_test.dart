import 'package:test/test.dart';
import 'package:transport_proxy/transport_proxy.dart';

void main() {
  test('initialization serializes to the proxy headers', () {
    const init = ProxyInit(transportId: 'actor', group: 'group');

    expect(init.toHeaders(), {
      'claudare-transport-id': 'actor',
      'claudare-group': 'group',
    });
  });

  test('initialization preserves values through a header round trip', () {
    const original = ProxyInit(transportId: ' actor ', group: ' group ');

    final decoded = ProxyInit.fromHeaders(original.toHeaders());

    expect(decoded.transportId, original.transportId);
    expect(decoded.group, original.group);
  });

  for (final header in ['claudare-transport-id', 'claudare-group']) {
    test('missing $header throws FormatException', () {
      final headers = const ProxyInit(
        transportId: 'actor',
        group: 'group',
      ).toHeaders()..remove(header);

      expect(() => ProxyInit.fromHeaders(headers), throwsFormatException);
    });

    for (final value in ['', ' \t\n ']) {
      test(
        'blank $header ${value.isEmpty ? 'empty' : 'whitespace'} is rejected',
        () {
          final headers = const ProxyInit(
            transportId: 'actor',
            group: 'group',
          ).toHeaders()..[header] = value;

          expect(() => ProxyInit.fromHeaders(headers), throwsFormatException);
        },
      );
    }
  }
}
