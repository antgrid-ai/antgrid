import 'package:antgrid/lead/custom_instructions.dart';
import 'package:antgrid/models/session_target.dart';
import 'package:antgrid/providers/account_machines.dart';
import 'package:antgrid/providers/agent_transport.dart'
    show selectedTargetProvider;
import 'package:antgrid/providers/custom_instructions.dart';
import 'package:antgrid/providers/value_controller.dart';
import 'package:flutter_riverpod/misc.dart' show Override;

/// A focused project on machine `m2`, unless [focused] says otherwise, whose
/// custom instructions read as [read]. [onRead] hears each time it is asked.
List<Override> instructionsOverrides(
  CustomInstructionsRead read, {
  SessionTarget? focused = const RemoteProject(
    machineUuid: 'm2',
    projectId: 'p',
  ),
  void Function()? onRead,
}) => [
  selectedTargetProvider.overrideWith(() => ValueController(focused)),
  accountMachinesProvider.overrideWithValue(const {'m2': 'Studio PC'}),
  machineConnectedProvider.overrideWith((ref, _) => true),
  machineConnectingProvider.overrideWith((ref, _) => false),
  customInstructionsProvider.overrideWith((ref, _) async {
    onRead?.call();
    return read;
  }),
];
