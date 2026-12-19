import 'package:antgrid/demo/demo_identity.dart';
import 'package:antgrid/demo/demo_transport.dart';
import 'package:antgrid_relay_client/antgrid_relay_client.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the demo answers lead:request with a refusal', () async {
    final transport = DemoTransport();
    addTearDown(transport.dispose);
    await transport.connect();
    final seen = <InboundMessage>[];
    transport.messages.listen(seen.add);
    await Future<void>.delayed(Duration.zero);
    seen.clear();

    await transport.send({
      'type': 'lead:request',
      'requestId': 'r1',
      'action': {'kind': 'pause_lead'},
    });
    transport.drainScript();
    await Future<void>.delayed(Duration.zero);

    final result = seen
        .map((m) => m.json)
        .firstWhere((j) => j['type'] == 'lead:result');
    expect(result['requestId'], 'r1');
    expect(result['ok'], isFalse);
    expect((result['error'] as Map)['code'], kDemoRefusalCode);
  });
}
