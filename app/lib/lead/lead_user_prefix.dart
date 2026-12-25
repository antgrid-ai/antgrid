/// Hand-mirrored from `LEAD_USER_PREFIX_RE` in bridge/src/lead/templates.ts;
/// lead_user_prefix_mirror_gate_test.dart fails if the two patterns differ.
const String kLeadUserPrefixPattern =
    r'^\[Antgrid · message ([0-9a-f-]{36})(?: · [^\n\]]*)?\]\n';

final RegExp kLeadUserPrefixRe = RegExp(kLeadUserPrefixPattern);

/// The message id in a Lead transcript user row's prefix line, or null.
String? leadUserMessageIdOf(String text) =>
    kLeadUserPrefixRe.firstMatch(text)?.group(1);

const String _kAnswerPrefix =
    r'\[Antgrid · message [0-9a-f-]{36} · [^\n\]]*answer to your question \d+[^\n\]]*\]\n';

final RegExp _kAnswerRe = RegExp('^$_kAnswerPrefix');

/// Where the next answer starts in a row that carries every answer to one card.
final RegExp _kNextAnswerRe = RegExp('\\n\\n(?=$_kAnswerPrefix)');

/// The user messages one Lead transcript row carries, each with its own prefix
/// line: one per answer for a card's answers, otherwise [text] itself. Any
/// other message stays whole, whatever the user pasted into it.
List<String> leadUserMessagesIn(String text) =>
    _kAnswerRe.hasMatch(text) ? text.split(_kNextAnswerRe) : [text];

/// [text] without its prefix line; unchanged when it has none.
String stripLeadUserPrefix(String text) =>
    text.replaceFirst(kLeadUserPrefixRe, '');
