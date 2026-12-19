/// Hand-mirrored from `LEAD_USER_PREFIX_RE` in bridge/src/lead/templates.ts;
/// lead_user_prefix_mirror_gate_test.dart fails if the two patterns differ.
const String kLeadUserPrefixPattern =
    r'^\[Antgrid · message ([0-9a-f-]{36})(?: · [^\n\]]*)?\]\n';

final RegExp kLeadUserPrefixRe = RegExp(kLeadUserPrefixPattern);

/// The message id in a Lead transcript user row's prefix line, or null.
String? leadUserMessageIdOf(String text) =>
    kLeadUserPrefixRe.firstMatch(text)?.group(1);

/// [text] without its prefix line; unchanged when it has none.
String stripLeadUserPrefix(String text) =>
    text.replaceFirst(kLeadUserPrefixRe, '');
