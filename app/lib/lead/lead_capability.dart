import '../models/agent_descriptor.dart';

/// Whether a machine's bridge can run a Lead right now. A bridge older than the
/// Lead never sends `leadCapable`, and a bridge with the Lead turned off sends
/// `false` for every tool, so both read as unsupported and hide every Lead
/// surface; one tool that can lead is the whole test.
bool machineSupportsLead(Iterable<AgentDescriptor> descriptors) =>
    descriptors.any((d) => d.leadCapable == true);

/// Tools that may run as the Lead, in descriptor order.
List<AgentDescriptor> leadCapableTools(Iterable<AgentDescriptor> descriptors) =>
    [
      for (final d in descriptors)
        if (d.leadCapable == true) d,
    ];

/// Tools listed under "Can't be the lead", in descriptor order.
List<AgentDescriptor> leadIncapableTools(
  Iterable<AgentDescriptor> descriptors,
) => [
  for (final d in descriptors)
    if (d.leadCapable == false) d,
];
