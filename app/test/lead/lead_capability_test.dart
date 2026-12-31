import 'package:antgrid/lead/lead_capability.dart';
import 'package:antgrid/models/agent_descriptor.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _wire(String tool, {Object? leadCapable}) => {
  'tool': tool,
  'label': tool,
  'chatCapable': true,
  'approvalPolicies': {
    'terminal': ['default'],
    'chat': ['default'],
  },
  'leadCapable': ?leadCapable,
};

AgentDescriptor _d(String tool, {Object? leadCapable}) =>
    AgentDescriptor.fromJson(_wire(tool, leadCapable: leadCapable))!;

void main() {
  test('descriptors without leadCapable hide every Orchestrator surface', () {
    expect(machineSupportsLead([_d('a'), _d('b')]), isFalse);
    expect(_d('a', leadCapable: 'yes').leadCapable, isNull);
  });

  test('a flag-off bridge hides every Orchestrator surface', () {
    expect(
      machineSupportsLead([
        _d('a', leadCapable: false),
        _d('b', leadCapable: false),
      ]),
      isFalse,
    );
  });

  test('one leadCapable true is enough', () {
    expect(
      machineSupportsLead([_d('a', leadCapable: false), _d('b', leadCapable: true)]),
      isTrue,
    );
    expect(_d('b', leadCapable: true).canLead, isTrue);
  });

  test('leadCapableTools and leadIncapableTools split in order', () {
    final ds = [
      _d('a', leadCapable: true),
      _d('b', leadCapable: false),
      _d('c'),
      _d('d', leadCapable: true),
      _d('e', leadCapable: false),
    ];
    expect(leadCapableTools(ds).map((d) => d.tool), ['a', 'd']);
    expect(leadIncapableTools(ds).map((d) => d.tool), ['b', 'e']);
  });

  test('leadHandOver is off unless the bridge says so, and round-trips', () {
    expect(_d('a', leadCapable: true).leadHandOver, isFalse);
    final d = AgentDescriptor.fromJson({
      ..._wire('a', leadCapable: true),
      'leadHandOver': true,
    })!;
    expect(d.leadHandOver, isTrue);
    expect(AgentDescriptor.fromJson(d.toJson()), d);
    expect(d.withoutLead().leadHandOver, isFalse);
  });

  test('leadUnavailable keeps only the known reasons and round-trips', () {
    final d = AgentDescriptor.fromJson({
      ..._wire('a', leadCapable: false),
      'leadUnavailable': 'not_yet',
    })!;
    expect(d.leadUnavailable, 'not_yet');
    expect(AgentDescriptor.fromJson(d.toJson()), d);
    final other = AgentDescriptor.fromJson({
      ..._wire('a', leadCapable: false),
      'leadUnavailable': 'whatever',
    })!;
    expect(other.leadUnavailable, isNull);
  });
}
