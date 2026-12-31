/// One agent as the bridge's registry describes it, independent of whether the
/// reporting machine has it installed.
///
/// Hand-mirrors `AgentDescriptorSchema` in `bridge/src/protocol.ts`, per the
/// convention that the Dart side mirrors the TS Zod schemas by hand. It is the
/// static half of the tools advertisement: `agent:tools.tools[]` says what is on
/// PATH on one machine, this says what each agent IS. That distinction is why
/// the app can no longer answer these questions itself — a cached session row
/// belongs to a machine whose tools were never probed here.
///
/// Capability fields are required; installation links may be absent on older
/// bridges or adapters. The ARRAY is optional, and a key missing from the catalog means
/// "no bridge has told us about this agent" — never a set of false
/// capabilities.
class AgentDescriptor {
  /// Bridge registry key (`AgentKey` in `bridge/src/agents/types.ts`).
  final String tool;

  /// Display name. Authoritative: the app has no table to fall back to beyond
  /// the raw key.
  final String label;

  final String? installUrl;

  /// The agent has a chat driver, so a session of it can run in chat mode.
  final bool chatCapable;

  /// Whether this agent can run as a project's Lead. Null means the bridge
  /// predates the Lead; a bridge with the Lead turned off sends false.
  final bool? leadCapable;

  /// Why a tool that cannot lead cannot: `not_yet` or `no_read_only`. Anything
  /// else reads null so an unknown reason never renders as a known one.
  final String? leadUnavailable;

  bool get canLead => leadCapable == true;

  /// Whether the bridge can hand a session of this agent over to the Lead. An
  /// older bridge drops the session from the message and sends it without, so
  /// the hand over must never be offered unless this is true.
  final bool leadHandOver;

  final List<String> terminalApprovalPolicies;
  final List<String> chatApprovalPolicies;
  final String? approvalPolicyRisk;

  const AgentDescriptor({
    required this.tool,
    required this.label,
    this.installUrl,
    required this.chatCapable,
    this.terminalApprovalPolicies = const ['default'],
    this.chatApprovalPolicies = const ['default'],
    this.approvalPolicyRisk,
    this.leadCapable,
    this.leadUnavailable,
    this.leadHandOver = false,
  });

  /// Null for a malformed entry. A partial descriptor (no `tool`, `label` or
  /// `chatCapable`) is dropped rather than defaulted: a missing field would
  /// otherwise become a confident `false`, which is the exact failure the
  /// descriptor exists to remove. Keys an older bridge still sends for removed
  /// capabilities are ignored.
  static AgentDescriptor? fromJson(Map<String, dynamic> json) {
    final tool = json['tool'];
    final label = json['label'];
    final chatCapable = json['chatCapable'];
    if (tool is! String ||
        tool.isEmpty ||
        label is! String ||
        chatCapable is! bool) {
      return null;
    }
    final policies = json['approvalPolicies'];
    final terminalPolicies = policies is Map && policies['terminal'] is List
        ? (policies['terminal'] as List).whereType<String>().toList()
        : const <String>['default'];
    final chatPolicies = policies is Map && policies['chat'] is List
        ? (policies['chat'] as List).whereType<String>().toList()
        : const <String>['default'];
    return AgentDescriptor(
      tool: tool,
      label: label,
      installUrl: json['installUrl'] is String
          ? json['installUrl'] as String
          : null,
      chatCapable: chatCapable,
      terminalApprovalPolicies: terminalPolicies,
      chatApprovalPolicies: chatPolicies,
      approvalPolicyRisk: json['approvalPolicyRisk'] as String?,
      leadCapable: json['leadCapable'] is bool
          ? json['leadCapable'] as bool
          : null,
      leadUnavailable:
          json['leadUnavailable'] == 'not_yet' ||
              json['leadUnavailable'] == 'no_read_only'
          ? json['leadUnavailable'] as String
          : null,
      leadHandOver: json['leadHandOver'] == true,
    );
  }

  /// The copy the cross-machine catalog keeps. Lead support depends on each
  /// bridge's flag, so merging it would make adverts from two machines
  /// overwrite each other (catalog churn and disk writes); it lives per machine
  /// in `machineAgentDescriptorsProvider`.
  AgentDescriptor withoutLead() =>
      (leadCapable == null && leadUnavailable == null && !leadHandOver)
      ? this
      : AgentDescriptor(
          tool: tool,
          label: label,
          installUrl: installUrl,
          chatCapable: chatCapable,
          terminalApprovalPolicies: terminalApprovalPolicies,
          chatApprovalPolicies: chatApprovalPolicies,
          approvalPolicyRisk: approvalPolicyRisk,
        );

  /// Round-trips through [fromJson], so the persisted catalog and the wire
  /// frame stay one shape.
  Map<String, dynamic> toJson() => {
    'tool': tool,
    'label': label,
    if (installUrl != null) 'installUrl': installUrl,
    'chatCapable': chatCapable,
    'approvalPolicies': {
      'terminal': terminalApprovalPolicies,
      'chat': chatApprovalPolicies,
    },
    if (approvalPolicyRisk != null) 'approvalPolicyRisk': approvalPolicyRisk,
    if (leadCapable != null) 'leadCapable': leadCapable,
    if (leadUnavailable != null) 'leadUnavailable': leadUnavailable,
    if (leadHandOver) 'leadHandOver': true,
  };

  // Value equality is load-bearing: the catalog notifier compares a merged map
  // against the current one to decide whether to persist, and a re-advert of an
  // unchanged registry must not write to disk or notify watchers.
  @override
  bool operator ==(Object other) =>
      other is AgentDescriptor &&
      other.tool == tool &&
      other.label == label &&
      other.installUrl == installUrl &&
      other.chatCapable == chatCapable &&
      _listEquals(other.terminalApprovalPolicies, terminalApprovalPolicies) &&
      _listEquals(other.chatApprovalPolicies, chatApprovalPolicies) &&
      other.approvalPolicyRisk == approvalPolicyRisk &&
      other.leadCapable == leadCapable &&
      other.leadUnavailable == leadUnavailable &&
      other.leadHandOver == leadHandOver;

  @override
  int get hashCode => Object.hash(
    tool,
    label,
    installUrl,
    chatCapable,
    Object.hashAll(terminalApprovalPolicies),
    Object.hashAll(chatApprovalPolicies),
    approvalPolicyRisk,
    leadCapable,
    leadUnavailable,
    leadHandOver,
  );
}

bool _listEquals(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
