import 'package:test/test.dart';
import 'package:transport_proxy/transport_proxy.dart';

void main() {
  test('initialization serializes to the proxy headers', () {
    const init = ProxyInit(group: 'group');

    expect(init.toHeaders(), {'claudare-group': 'group'});
  });

  test('initialization preserves values through a header round trip', () {
    const original = ProxyInit(group: ' group ');

    final decoded = ProxyInit.fromHeaders(original.toHeaders());

    expect(decoded.group, original.group);
  });

  for (final header in ['claudare-group']) {
    test('missing $header throws FormatException', () {
      final headers = const ProxyInit(group: 'group').toHeaders()
        ..remove(header);

      expect(() => ProxyInit.fromHeaders(headers), throwsFormatException);
    });

    for (final value in ['', ' \t\n ']) {
      test(
        'blank $header ${value.isEmpty ? 'empty' : 'whitespace'} is rejected',
        () {
          final headers = const ProxyInit(group: 'group').toHeaders()
            ..[header] = value;

          expect(() => ProxyInit.fromHeaders(headers), throwsFormatException);
        },
      );
    }
  }
}
