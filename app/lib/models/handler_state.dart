import 'fetch_status.dart';

enum HandlerRunState { watching, handling, needsYou, parked }

HandlerRunState? handlerRunStateFromWire(String s) {
  switch (s) {
    case 'watching':
      return HandlerRunState.watching;
    case 'handling':
      return HandlerRunState.handling;
    case 'needsYou':
    case 'needs_you':
      return HandlerRunState.needsYou;
    case 'parked':
      return HandlerRunState.parked;
    default:
      return null;
  }
}

String handlerRunStateToWire(HandlerRunState s) {
  switch (s) {
    case HandlerRunState.watching:
      return 'watching';
    case HandlerRunState.handling:
      return 'handling';
    case HandlerRunState.needsYou:
      return 'needs_you';
    case HandlerRunState.parked:
      return 'parked';
  }
}

/// What the judge looks for and asks about, added on top of the rules it
/// already judges under. Mirrors the bridge's `HandlerLensSchema`
/// (`bridge/src/protocol.ts`); the text behind each id is bridge-authored and
/// never travels on the wire, which is why a lens is an id and not free text.
///
/// A lens adds questions and nothing else. It never moves the line between
/// handling and escalating — the bridge's RULES own that line — so no surface
/// may present one as an autonomy or a speed dial.
enum HandlerLens { pm, qa, critic, release }

/// Null for anything this build cannot name, and for the absence that IS the
/// unnamed default. Callers keep the raw wire string beside the result: an id a
/// newer bridge added has to render as itself, never as the default.
HandlerLens? handlerLensFromWire(dynamic s) => switch (s) {
  'pm' => HandlerLens.pm,
  'qa' => HandlerLens.qa,
  'critic' => HandlerLens.critic,
  'release' => HandlerLens.release,
  _ => null,
};

/// The wire spelling, the one place the enum is turned back into the string
/// `handler:configure` carries.
String handlerLensToWire(HandlerLens l) => switch (l) {
  HandlerLens.pm => 'pm',
  HandlerLens.qa => 'qa',
  HandlerLens.critic => 'critic',
  HandlerLens.release => 'release',
};

/// Picker label — the STANCE the preset takes, not the job title it used to be
/// named for (a role name teaches nothing about what changes). Painted as
/// written by the picker — the phrase is what the user reads to decide
/// with, so nothing recases it. Kept to 16 chars or under so the same word
/// serves the PA bar's tighter row (`handler_pa_bar.dart`) — one vocabulary,
/// not a short set forked off this one.
String handlerLensLabel(HandlerLens l) => switch (l) {
  HandlerLens.pm => 'Stays in scope',
  HandlerLens.qa => 'Proof it works',
  HandlerLens.critic => 'What could break',
  HandlerLens.release => 'Ready to ship',
};

/// The default has no stance name on purpose: it is the floor every session
/// judges under regardless of pick, so it is offered as what it adds — nothing
/// — rather than as a fifth stance.
const String handlerLensDefaultLabel = 'Nothing extra';

/// The sixth chip: a user-authored stance, exclusive with the four presets and
/// with [handlerLensDefaultLabel] — picking one always clears the others
/// rather than combining with them. Never a wire id: choosing it clears
/// [HandlerLensPick.roleId] and carries the user's own text as
/// [HandlerLensPick.brief] instead, so the bar and the sheet need this label
/// for a pick no [HandlerLens] value can name.
const String handlerLensOwnLabel = 'Your own';

/// One line of what the judge additionally asks under a lens, shown beneath the
/// picker; null is the unnamed default. Every line here describes QUESTIONS —
/// one promising more or less autonomy would describe a dial this is not.
String handlerLensBlurb(HandlerLens? l) => switch (l) {
  null =>
    "Judges each pause against your goal and the backlog — whether a step serves the intent, and whether an item's evidence closes it.",
  HandlerLens.pm =>
    'Asks which backlog item a step serves and what remains before an item counts as finished; reports what you will be able to see or do.',
  HandlerLens.qa =>
    'Asks the agent to run what proves an item and show the result, and names what is still unverified.',
  HandlerLens.critic =>
    'Asks what the agent ruled out and what breaks if it is wrong — one probe per stop, at a close or before an irreversible step.',
  HandlerLens.release =>
    'Asks whether the tests ran and the docs, migrations and changelog exist, and reports what still stands between the work and a release.',
};

/// What the caption says while the judge cannot run headless. The lens is
/// stored and inert, and a control that reads as running while every pause
/// comes to the user is the one claim this must never make.
const String handlerLensParkedBlurb =
    'Stored, but not running — nothing is being judged, so every pause comes '
    'to you whatever this says.';

/// What it says when this machine has never named the lenses it accepts. It
/// asserts only that — the frame may predate lenses or simply not have arrived
/// — because naming a cause this app cannot check is how a caption starts
/// lying about a machine that is merely slow.
const String handlerLensUnreportedBlurb =
    'This machine has not named the lenses it reads, so there is nothing to '
    'pick here yet.';

/// What it says while this app has not been told which lens the session runs:
/// a cold cache over a session the far end still holds one for. Never the
/// default's own line — painting that would report a pick nobody stated.
const String handlerLensUnsetBlurb = 'Runs as it was last set on this machine.';

/// What it says when the session runs an id this build cannot name — a newer
/// machine's lens. The pick is real and is left alone until the user replaces
/// it, which one tap does.
const String handlerLensUnknownBlurb =
    "This session is judging under a lens this build can't name — picking one "
    'replaces it.';

/// What the bridge will print of a brief, mirrored by hand from
/// `MAX_BRIEF_CHARS` (`bridge/src/handler/decision.ts`). The bridge clips in
/// UTF-16 code units and never refuses on length, so a field counting anything
/// else can only cost an emoji-heavy brief its tail.
const int handlerMaxBriefChars = 1000;

/// A session's lens and brief as a surface seeds from them.
///
/// A null pick means this app has NOT been told — a cold cache, or a machine
/// that never advertised lenses — and renders with nothing selected. A null
/// [HandlerLensPick.roleId] INSIDE a pick is the unnamed default, which is a
/// real answer. The raw wire string is what is carried, so an id this build
/// cannot name is shown as itself rather than collapsed into the default.
typedef HandlerLensPick = ({String? roleId, String? brief});

/// How much of the Handler an armed session can actually get. Mirrors the
/// bridge's `HandlerObservability` (`bridge/src/handler/engine.ts`), carried on
/// each session snapshot.
///
/// The three are separate user-facing facts and must never be folded together:
/// [unsupported] means nothing this session does ever reaches the handler, so
/// arming it stays silent, while [escalateOnly] means the handler is watching
/// and simply has no judge to answer with.
enum HandlerObservability {
  /// The handler sees the session and its judge can run headless.
  full,

  /// The handler sees the session, but its judge cannot run headless — every
  /// pause reaches the user instead of being handled.
  escalateOnly,

  /// The session's agent reports nothing the handler can act on.
  unsupported,
}

/// Null for an unknown value — including the absence an older bridge sends.
/// Callers must render null as "not reported", never as [unsupported]: claiming
/// a session is unwatchable because the bridge is old is the same class of lie
/// this field exists to remove.
HandlerObservability? handlerObservabilityFromWire(dynamic s) {
  switch (s) {
    case 'full':
      return HandlerObservability.full;
    case 'escalate_only':
      return HandlerObservability.escalateOnly;
    case 'unsupported':
      return HandlerObservability.unsupported;
    default:
      return null;
  }
}

/// One entry of the live instruction stack. Mirrors the bridge's
/// `InstructionItemWire` (`bridge/src/protocol.ts`) field for field.
class HandlerInstructionItem {
  /// Stable across the session — the bridge's evaluator answers with ids and
  /// never with prose, so this is what a transition addresses.
  final String id;
  final String text;

  /// Ids this item waits on, extracted from the user's own ordering words. The
  /// bridge derives `blocked` from them; the app never authors one.
  final List<String>? dependsOn;
  final String? condition;

  // 'queued' | 'active' | 'done' | 'blocked' | 'skipped' | 'failed'
  final String status;
  final String? outcome;

  /// Verbatim transcript substring justifying the current [status].
  final String? evidence;
  final int createdAt;

  const HandlerInstructionItem({
    required this.id,
    required this.text,
    this.dependsOn,
    this.condition,
    required this.status,
    this.outcome,
    this.evidence,
    required this.createdAt,
  });

  static HandlerInstructionItem? fromWire(dynamic json) {
    if (json is! Map) return null;
    final id = json['id'];
    final text = json['text'];
    final status = json['status'];
    final createdAt = json['createdAt'];
    if (id is! String ||
        text is! String ||
        status is! String ||
        createdAt is! num) {
      return null;
    }
    final dependsOnJson = json['dependsOn'];
    if (dependsOnJson != null &&
        (dependsOnJson is! List || dependsOnJson.any((e) => e is! String))) {
      return null;
    }
    final condition = json['condition'];
    final outcome = json['outcome'];
    final evidence = json['evidence'];
    if ((condition != null && condition is! String) ||
        (outcome != null && outcome is! String) ||
        (evidence != null && evidence is! String)) {
      return null;
    }
    return HandlerInstructionItem(
      id: id,
      text: text,
      dependsOn: dependsOnJson?.cast<String>(),
      condition: condition as String?,
      status: status,
      outcome: outcome as String?,
      evidence: evidence as String?,
      createdAt: createdAt.toInt(),
    );
  }

  Map<String, dynamic> toWire() => {
    'id': id,
    'text': text,
    if (dependsOn != null) 'dependsOn': dependsOn,
    if (condition != null) 'condition': condition,
    'status': status,
    if (outcome != null) 'outcome': outcome,
    if (evidence != null) 'evidence': evidence,
    'createdAt': createdAt,
  };
}

enum HandlerAvailabilityState { unknown, preparing, available, unavailable }

class HandlerAvailability {
  final HandlerAvailabilityState state;
  final String? reason;

  const HandlerAvailability(this.state, {this.reason});

  String? get note {
    return switch (state) {
      HandlerAvailabilityState.available => null,
      HandlerAvailabilityState.preparing =>
        'Waiting for the agent integration to connect.',
      HandlerAvailabilityState.unknown =>
        'Waiting for monitoring confirmation.',
      HandlerAvailabilityState.unavailable => _unavailableNote,
    };
  }

  String get _unavailableNote {
    final detail = reason?.trim();
    if (detail == null || detail.isEmpty) {
      return 'Antgrid can\'t monitor this session. Start or restart the agent '
          'to try again.';
    }
    final separator = RegExp(r'[.!?]$').hasMatch(detail) ? ' ' : '. ';
    return '$detail${separator}Start or restart the agent to try again.';
  }

  static HandlerAvailability? fromWire(dynamic value) {
    if (value is! Map) return null;
    final state = switch (value['state']) {
      'unknown' => HandlerAvailabilityState.unknown,
      'preparing' => HandlerAvailabilityState.preparing,
      'available' => HandlerAvailabilityState.available,
      'unavailable' => HandlerAvailabilityState.unavailable,
      _ => null,
    };
    if (state == null) return null;
    return HandlerAvailability(
      state,
      reason: value['reason'] is String ? value['reason'] as String : null,
    );
  }
}

/// One armed handler session (per terminal). Mirrors the bridge's
/// `HandlerSessionSnapshot` (`bridge/src/protocol.ts`).
class HandlerSessionState {
  final String terminalId;
  final HandlerRunState runState;
  final int pendingEscalations;
  final int armedAt;

  /// The session objective, and the live instruction stack working towards it.
  /// An item's own status is the whole record of progress — nothing
  /// accumulates alongside the backlog.
  final String goal;
  final List<HandlerInstructionItem> backlog;

  /// A window onto the user's own instruction stack — entry #1 (which [goal]
  /// mirrors) followed by the newest up to four, oldest first. Never the whole
  /// list: the bridge keeps every sentence the user ever typed
  /// (`bridge/src/handler/session-store.ts`), but only this much travels.
  /// Empty is a real answer, not "not reported" — a bridge that HAS this field
  /// always sends it, including empty for an armed session nobody has
  /// instructed yet, the same voice [askAnswer] and [roleId] already speak.
  final List<String> instructions;

  /// How many entries the bridge is actually holding — RETAINED, not lifetime:
  /// `pushInstruction` splices the oldest away past its cap and nothing counts
  /// the drops. `instructionsTotal - instructions.length` is the number elided
  /// between entry #1 and the newest few, which is what makes the window
  /// readable as "+N more" without a second count that could disagree with it.
  final int instructionsTotal;

  /// Unanswered escalations replayed with every status snapshot, so the
  /// "needs you" list survives app restarts and reconnects (the one-shot
  /// `handler:escalation` push alone would be lost with the process).
  final List<HandlerEscalation> escalations;

  /// Per-session judge overrides (null = the session's own tool / the judge
  /// CLI's default model). Mirrors the wire snapshot.
  final String? judgeTool;
  final String? judgeModel;

  /// The BACKOFF POLICY the bridge picked ('limit' = wait out the provider's
  /// own window, 'outage' = exponential retry) and the epoch-ms wake deadline.
  /// Both are present only while [runState] is [HandlerRunState.parked]; a park
  /// with no known deadline leaves [parkedUntil] null.
  ///
  /// [parkKind] is NOT a reason and must never be rendered as one — every park
  /// that is not a provider limit is filed under 'outage', Handler's own judge
  /// failing included. [parkCause] is the attribution, and the only one of the
  /// two a surface may put into words (see `handlerParkReason`).
  final String? parkKind;
  final int? parkedUntil;

  /// WHOSE system stopped serving us, absent on a bridge that predates the
  /// field. Kept raw like [roleId]: a cause a newer bridge names must fall back
  /// to the kind's own weaker copy rather than be dropped.
  final String? parkCause;

  /// What the handler can actually do with THIS armed session, as the bridge
  /// reports it. Null = not reported (a bridge predating the field) — the UI
  /// then claims nothing either way.
  ///
  /// This is the post-arm fact. The pre-arm one — "could an agent of this kind
  /// be watched at all" — is the agent catalog's `handlerTerminal`/
  /// `handlerChat`, and the two are not interchangeable: the catalog describes
  /// an agent, this describes a session (its live mode and its judge pick).
  final HandlerObservability? observability;
  final HandlerAvailability? availability;

  /// Whether this bridge can be TOLD the answer to one of this session's asks —
  /// `handler:answer` for a tap, an escalationId-bearing `handler:instruct` for
  /// free text. False from a bridge that has neither.
  ///
  /// Presence on the wire is the whole signal, the way `observability`'s is.
  /// The ask row cannot advertise itself: a bridge can read `nonBlocking` off a
  /// record a newer bridge wrote and re-emit it faithfully while having no verb
  /// that answers one, so an ungated row would render a one-tap that goes
  /// nowhere or a sheet whose text lands in the PTY.
  final bool askAnswer;

  /// An answer has been given and has not reached the agent yet. State rather
  /// than capability — it is the only surface that would ever expose a relay
  /// that failed or is still waiting on the agent's next event.
  final bool askAnswerPending;

  /// This bridge banks an answer to a BLOCKING escalation for its judge when the
  /// frame says the words were already delivered into the session. Capability, the
  /// way [askAnswer] is: a bridge without it reads the same `escalationId` as an
  /// ordinary instruction and mints a session-long authorization grant out of the
  /// user's answer.
  final bool escalationAnswer;

  /// The lens this session judges under, as the bridge resolved it. Kept as the
  /// raw wire string — [role] resolves it — so an id a newer bridge added is
  /// never quietly rendered as the default.
  ///
  /// State, not capability: absent is the unnamed default rather than a bridge
  /// that cannot do lenses. What a machine ACCEPTS is [HandlerState.lenses].
  final String? roleId;

  /// The user's brief beneath the lens, non-empty or null: the bridge omits an
  /// empty one, and an empty string on a surface would read as a brief that
  /// says nothing rather than as no brief at all.
  final String? brief;

  const HandlerSessionState({
    required this.terminalId,
    required this.runState,
    required this.pendingEscalations,
    required this.armedAt,
    required this.goal,
    required this.backlog,
    this.instructions = const [],
    this.instructionsTotal = 0,
    required this.escalations,
    this.judgeTool,
    this.judgeModel,
    this.parkKind,
    this.parkedUntil,
    this.parkCause,
    this.observability,
    this.availability,
    this.askAnswer = false,
    this.askAnswerPending = false,
    this.escalationAnswer = false,
    this.roleId,
    this.brief,
  });

  int get backlogTotal => backlog.length;

  /// The lens as this build knows it. Null for the unnamed default AND for an
  /// id it cannot name — [roleId] is what tells those two apart.
  HandlerLens? get role => handlerLensFromWire(roleId);

  /// Whether everything standing on this session is a question the agent is
  /// working past. A `guard_blocked` report parses as blocking, so a session
  /// holding one keeps the loud word — nothing but a Dismiss retires it.
  ///
  /// Reads the GATED rows: `HandlerService` clears `nonBlocking` on every
  /// emission for a session that cannot be answered, so this is false on a
  /// bridge that would leave the user's answer nowhere to go.
  bool get asksOnly =>
      escalations.isNotEmpty && escalations.every((e) => e.nonBlocking);

  /// Only `done` counts, never the other terminal states: `skipped` and
  /// `failed` close an item without achieving it, and reporting them as
  /// progress is the summary-inflation failure mode this guards against.
  int get backlogDone => backlog.where((i) => i.status == 'done').length;

  /// What to show as "what the user asked for", from whichever of the two
  /// fields a bridge actually sent. [instructions] wins whenever a bridge
  /// populated it; a bridge that predates the field sends none, so this falls
  /// back to the single sentence [goal] already carries — which is exactly how
  /// this session rendered before [instructions] existed, and must keep
  /// rendering for a bridge that still doesn't send it.
  List<String> get askedFor => instructions.isNotEmpty
      ? instructions
      : (goal.trim().isEmpty ? const [] : [goal.trim()]);

  /// The count to show beside [askedFor]. Reads [instructionsTotal] only while
  /// [instructions] is actually populated — an older bridge's [goal] fallback
  /// has no retained-count concept of its own, so its total is simply how many
  /// sentences [askedFor] is showing.
  int get askedForTotal =>
      instructions.isNotEmpty ? instructionsTotal : askedFor.length;

  // Re-lists every field on purpose, and both callers make that dangerous:
  // `_applyEscalationFloors` and `_dropRows` (`handler_service.dart`) run
  // inside `_emit` for every session on every frame, so a field left out of
  // this body resets to its default on every single emit while every fromWire
  // test stays green — no compile error, nothing to catch it but a reader
  // checking the list by hand.
  HandlerSessionState copyWith({
    HandlerRunState? runState,
    int? pendingEscalations,
    List<HandlerEscalation>? escalations,
  }) => HandlerSessionState(
    terminalId: terminalId,
    runState: runState ?? this.runState,
    pendingEscalations: pendingEscalations ?? this.pendingEscalations,
    armedAt: armedAt,
    goal: goal,
    backlog: backlog,
    instructions: instructions,
    instructionsTotal: instructionsTotal,
    escalations: escalations ?? this.escalations,
    judgeTool: judgeTool,
    judgeModel: judgeModel,
    parkKind: parkKind,
    parkedUntil: parkedUntil,
    parkCause: parkCause,
    observability: observability,
    availability: availability,
    askAnswer: askAnswer,
    askAnswerPending: askAnswerPending,
    escalationAnswer: escalationAnswer,
    roleId: roleId,
    brief: brief,
  );

  static HandlerSessionState? fromWire(dynamic json) {
    if (json is! Map) return null;
    final terminalId = json['terminalId'];
    final state = json['state'];
    final pendingEscalations = json['pendingEscalations'];
    final armedAt = json['armedAt'];
    final goal = json['goal'];
    final backlogJson = json['backlog'];
    if (terminalId is! String ||
        state is! String ||
        pendingEscalations is! num ||
        armedAt is! num ||
        goal is! String ||
        backlogJson is! List) {
      return null;
    }
    final runState = handlerRunStateFromWire(state);
    if (runState == null) return null;
    // Lenient like escalations below: a malformed item is recoverable detail —
    // rejecting the whole session over it would silently drop the armed card
    // (and its pending escalations) from the snapshot.
    final backlog = <HandlerInstructionItem>[];
    for (final e in backlogJson) {
      final item = HandlerInstructionItem.fromWire(e);
      if (item != null) backlog.add(item);
    }
    // Lenient (missing/malformed → empty) rather than rejecting the whole
    // session: an escalation row is recoverable detail, the armed session
    // itself is not.
    final escalations = <HandlerEscalation>[];
    final escalationsJson = json['escalations'];
    if (escalationsJson is List) {
      for (final e in escalationsJson) {
        final esc = HandlerEscalation.fromWire(terminalId, e);
        if (esc != null) escalations.add(esc);
      }
    }
    final judgeTool = json['judgeTool'];
    final judgeModel = json['judgeModel'];
    // Lenient like the rest: park detail is decoration on a session that must
    // render either way.
    final parkKind = json['parkKind'];
    final parkedUntil = json['parkedUntil'];
    final parkCause = json['parkCause'];
    // Both ask booleans degrade to false rather than rejecting the session, for
    // the reason every other lenient read here has: a capability the bridge did
    // not claim is one the app must not act on, and losing the armed card over
    // a wrong-typed flag would be a far larger failure than losing the feature.
    final askAnswer = json['askAnswer'];
    final askAnswerPending = json['askAnswerPending'];
    final escalationAnswer = json['escalationAnswer'];
    // Lenient like everything else here, and kept raw: a role this build cannot
    // name still belongs on the bar as itself, and neither it nor a malformed
    // brief is worth losing the armed session over.
    final role = json['role'];
    final brief = json['brief'];
    // Nested, not two sibling keys — the same reason `HandlerWrapUpOutcome`
    // keeps `{total, items}` together rather than a second `more` field: two
    // numbers that must agree are two numbers that can disagree. Absence
    // means an older bridge, not "no instructions" (that is `{total: 0, items:
    // []}`, a real and durable state for an armed session nobody has
    // instructed), so the fallback below reproduces exactly what this session
    // rendered before this field existed: [goal] alone.
    //
    // Otherwise lenient in the OPPOSITE direction from every read above: a
    // bridge sending six entries or a 200-char one is sending truth, not
    // malformed input, so its own 5/120 bounds are never enforced here —
    // unlike `HandlerEscalationChoice`, which is bounded because a surface
    // renders it as a fixed-size chip. `total` is the one number worth
    // distrusting regardless, because unlike a role or a brief a bad one would
    // actually RENDER: clamped up to what was actually parsed, never trusted
    // outright.
    final instructionsJson = json['instructions'];
    var instructions = const <String>[];
    // Trimmed, to agree with `askedFor`'s own fallback: a whitespace-only goal
    // renders no row, so it must not be counted as one either.
    var instructionsTotal = goal.trim().isEmpty ? 0 : 1;
    if (instructionsJson is Map) {
      final itemsJson = instructionsJson['items'];
      if (itemsJson is List) {
        instructions = [
          for (final i in itemsJson)
            if (i is String && i.isNotEmpty) i,
        ];
        final rawTotal = instructionsJson['total'];
        final parsedTotal = rawTotal is num
            ? rawTotal.toInt()
            : instructions.length;
        instructionsTotal = parsedTotal < instructions.length
            ? instructions.length
            : parsedTotal;
      }
    }
    return HandlerSessionState(
      terminalId: terminalId,
      runState: runState,
      pendingEscalations: pendingEscalations.toInt(),
      armedAt: armedAt.toInt(),
      goal: goal,
      backlog: backlog,
      instructions: instructions,
      instructionsTotal: instructionsTotal,
      escalations: escalations,
      judgeTool: judgeTool is String ? judgeTool : null,
      judgeModel: judgeModel is String ? judgeModel : null,
      parkKind: parkKind is String ? parkKind : null,
      parkedUntil: parkedUntil is num ? parkedUntil.toInt() : null,
      parkCause: parkCause is String ? parkCause : null,
      observability: handlerObservabilityFromWire(json['observability']),
      availability: HandlerAvailability.fromWire(json['availability']),
      askAnswer: askAnswer is bool ? askAnswer : false,
      askAnswerPending: askAnswerPending is bool ? askAnswerPending : false,
      escalationAnswer: escalationAnswer is bool ? escalationAnswer : false,
      roleId: role is String ? role : null,
      brief: brief is String && brief.isNotEmpty ? brief : null,
    );
  }
}

/// One 1-tap answer offered on a decision card. Mirrors the bridge's
/// `EscalationChoiceWire` (`bridge/src/protocol.ts`) and
/// `EscalationChoiceSchema` (`bridge/src/handler/session-store.ts`) — three
/// hand-written copies of one shape, so the bounds below move with them.
class HandlerEscalationChoice {
  /// Stable semantic name (`approve` / `reject`) that survives a round-trip
  /// through an OS notification action. Identity, never authority: a tap sends
  /// [text], which the bridge authored, never anything the caller supplies.
  final String choiceId;

  /// Chip label.
  final String label;

  /// What the tap sends into the session. Surfaces MUST render this alongside
  /// [label] rather than behind it — `[Approve]` carries the judge's draft
  /// reply verbatim, and a one-tap the user cannot read is one they cannot
  /// refuse.
  final String text;

  /// What taking this one-tap commits to, judge-authored for the approve
  /// chip and engine-authored for reject. Optional: an older bridge, or one
  /// the judge left blank, draws the card exactly as it did before this
  /// field existed.
  final String? cost;

  const HandlerEscalationChoice({
    required this.choiceId,
    required this.label,
    required this.text,
    this.cost,
  });

  static const _maxChoiceId = 40;
  static const _maxLabel = 40;
  static const _maxText = 400;
  static const _maxCost = 160;

  /// The wire's own rule. A control character would render as an unreadable
  /// chip and, on the PTY path, submit an extra line past the answer.
  static final _printable = RegExp(r'^[^\x00-\x1f\x7f]+$');

  static HandlerEscalationChoice? fromWire(dynamic json) {
    if (json is! Map) return null;
    final choiceId = json['choiceId'];
    final label = json['label'];
    final text = json['text'];
    final cost = json['cost'];
    if (choiceId is! String ||
        label is! String ||
        text is! String ||
        choiceId.isEmpty ||
        choiceId.length > _maxChoiceId ||
        label.isEmpty ||
        label.length > _maxLabel ||
        // Whitespace-only or a control character draws a blank or garbled
        // button — reject the entry, not degrade it: a chip with no readable
        // label cannot be drawn at all, so there is nothing to fall back to.
        label.trim().isEmpty ||
        !_printable.hasMatch(label) ||
        text.length > _maxText ||
        // Whitespace alone is dropped by every consumer of [text] — the send
        // path refuses to submit a bare newline into a session — so it would
        // render as a chip that silently does nothing.
        text.trim().isEmpty ||
        !_printable.hasMatch(text)) {
      return null;
    }
    return HandlerEscalationChoice(
      choiceId: choiceId,
      label: label,
      text: text,
      // Degraded, unlike label/text: a malformed cost is a missing sub-line, and
      // rejecting the entry for one would cost the user the whole card (listFromWire
      // returns null on any bad entry). The two required fields keep the reject-the-row
      // polarity because without either the chip cannot be drawn at all.
      cost: cost is String && cost.trim().isNotEmpty && cost.length <= _maxCost
          ? cost
          : null,
    );
  }

  /// Parses the optional `choices` array carried by both the one-shot
  /// escalation push and the status replay. Returns null — never an empty list
  /// — whenever the row must fall back to the free-text reply sheet, so a
  /// surface renders a card exactly when this is non-null:
  ///
  ///  - the key is absent: an older bridge, or a draft this one declined to
  ///    make one-tappable. Tolerating absence is the whole compatibility
  ///    contract, the same one `kind` already established.
  ///  - [kind] is `resolve_in_session`. That escalation is an option-based
  ///    agent prompt, resolvable only where the session draws it — the chat
  ///    transcript's card, or the agent's own prompt in the terminal — and
  ///    either surface holds an id the escalation never carries; a chip on one
  ///    would inject text that answers nothing while the bridge clears the row
  ///    anyway. The
  ///    bridge refuses to mint these — this is the app's own floor, because a
  ///    dead button is invisible to whoever taps it.
  ///  - [kind] is `guard_blocked`. That row exists BECAUSE a guard refused this
  ///    exact text, so a one-tap would re-send it with the thinnest possible
  ///    human in the loop. The bridge refuses to mint these — this is the app's
  ///    own floor, for the same reason the `resolve_in_session` one is.
  ///  - the count is outside the wire's 2..3, or any entry is malformed. A card
  ///    is never one chip, so a partial list is dropped whole rather than
  ///    rendered short — and dropping only the choices keeps the escalation
  ///    itself answerable by text.
  ///  - two entries share a [choiceId]. A tap is resolved by first match, so a
  ///    repeated id sends the text of a chip the user did not read — which is
  ///    exactly what passing the id rather than the choice is supposed to make
  ///    impossible.
  static List<HandlerEscalationChoice>? listFromWire(
    dynamic json, {
    String? kind,
  }) {
    if (kind == 'resolve_in_session') return null;
    if (kind == 'guard_blocked') return null;
    if (json is! List || json.length < 2 || json.length > 3) return null;
    final choices = <HandlerEscalationChoice>[];
    for (final e in json) {
      final choice = fromWire(e);
      if (choice == null) return null;
      choices.add(choice);
    }
    if (choices.map((c) => c.choiceId).toSet().length != choices.length) {
      return null;
    }
    return choices;
  }
}

/// One tap-to-answer option on an ASK. Mirrors the `askOptions` element of
/// `OpenEscalationWire` (`bridge/src/protocol.ts`) and `OpenEscalationSchema`
/// (`bridge/src/handler/session-store.ts`) — three hand-written copies of one
/// shape, so the bounds below move with them.
///
/// Deliberately NOT a [HandlerEscalationChoice] and never carried in
/// [HandlerEscalation.choices]: a choice carries `text` that the ordinary reply
/// transport types into the session, and an ask must send the agent nothing.
/// There is no `text` here at all — a tap sends [choiceId] alone and the bridge
/// resolves the words from its own persisted row, so what the user reads on the
/// button is exactly what the judge is told they chose.
class HandlerAskOption {
  /// Stable name the bridge minted, so a tap can round-trip through an OS
  /// notification action. Identity, never authority.
  final String choiceId;

  /// The answer itself, in the judge's words. Bounded at 80 rather than the 40
  /// a chip label gets, because here the label IS the answer and has to carry a
  /// sentence rather than name one that travels separately.
  final String label;

  /// What choosing it costs. Required, because it is what the reader has
  /// instead of the verbatim `text` a quick choice shows them before they tap.
  final String cost;

  /// Whether the judge names this one as its pick. The wire spells it
  /// `true`-or-absent, so absent and `false` are one thing and this is a plain
  /// bool rather than a nullable one.
  final bool recommended;

  const HandlerAskOption({
    required this.choiceId,
    required this.label,
    required this.cost,
    this.recommended = false,
  });

  static const _maxChoiceId = 40;
  static const _maxLabel = 80;
  static const _maxCost = 160;

  static HandlerAskOption? fromWire(dynamic json) {
    if (json is! Map) return null;
    final choiceId = json['choiceId'];
    final label = json['label'];
    final cost = json['cost'];
    if (choiceId is! String ||
        label is! String ||
        cost is! String ||
        choiceId.isEmpty ||
        choiceId.length > _maxChoiceId ||
        label.isEmpty ||
        label.length > _maxLabel ||
        cost.isEmpty ||
        cost.length > _maxCost) {
      return null;
    }
    return HandlerAskOption(
      choiceId: choiceId,
      label: label,
      cost: cost,
      // Anything but the wire's own `true` reads as not recommended: a second
      // spelling of "no" must not become a second emphasised option.
      recommended: json['recommended'] == true,
    );
  }

  /// Parses the optional `askOptions` array carried by both the one-shot
  /// escalation push and the status replay. Returns null — never an empty list
  /// — whenever the options must be dropped, which leaves the QUESTION standing
  /// and answerable in the user's own words:
  ///
  ///  - the key is absent: an ordinary escalation, or an ask the judge offered
  ///    no options on.
  ///  - the count is outside the wire's 2..4, or any entry is malformed. One
  ///    button is not a choice, and a partial list hides the option the user
  ///    would have picked.
  ///  - two entries share a [choiceId]. A tap is resolved by first match, so a
  ///    repeated id answers with an option the user did not read — which is
  ///    exactly what sending the id rather than the words is supposed to make
  ///    impossible.
  ///
  /// Never the `return null`-the-whole-row idiom [HandlerEscalation.fromWire]
  /// uses for a wrong-typed `floorRule`: that idiom would cost the user the
  /// question itself over decoration on it.
  static List<HandlerAskOption>? listFromWire(dynamic json) {
    if (json is! List || json.length < 2 || json.length > 4) return null;
    final options = <HandlerAskOption>[];
    for (final e in json) {
      final option = fromWire(e);
      if (option == null) return null;
      options.add(option);
    }
    if (options.map((o) => o.choiceId).toSet().length != options.length) {
      return null;
    }
    return options;
  }
}

/// Urgent first, then oldest-first within each band.
///
/// The band exists for the rows that unblock a session for one tap: the engine
/// mints `high` itself, with no judge call at all, for a blocking prompt — a
/// permission request or a question the agent is stopped on right now — and a
/// flat oldest-first order filed those under every stale question already on
/// the list.
///
/// It is NOT only that. `escalate` passes the judge's own `notify.urgency`
/// through (bridge/src/handler/engine.ts), and the decide prompt offers the
/// model both words, so a judge-authored `high` sorts into the same band and
/// wears the same marker. Nothing on the wire tells the two apart today;
/// anything that needs to must reach for `kind`, not `urgency`.
///
/// Age still decides WITHIN a band and never across it: a `normal` that has
/// waited an hour is not the thing holding the agent up. An urgency a newer
/// bridge invents ranks as `normal` — the safe band, since it claims nothing.
int compareEscalations(HandlerEscalation a, HandlerEscalation b) {
  final byUrgency = _urgencyRank(a.urgency) - _urgencyRank(b.urgency);
  return byUrgency != 0 ? byUrgency : a.at.compareTo(b.at);
}

int _urgencyRank(String urgency) => urgency == 'high' ? 0 : 1;

class HandlerEscalation {
  final String escalationId;
  final String terminalId;
  final String question;
  final String reasoning;
  final String draftReply;
  final String urgency; // 'normal' | 'high'
  final String? floorRule;
  final int at;
  // Hand-mirror of OpenEscalationWire.kind (bridge/src/protocol.ts) and
  // OpenEscalationSchema (bridge/src/handler/session-store.ts); a bare String on
  // both sides, so a missed mirror is silent.
  //
  // null/'reply' → free-text reply sheet; 'resolve_in_session' → option-based
  // prompt answered where the session draws it (a chat slot's permission /
  // question card, a PTY agent's own prompt in the terminal);
  // 'guard_blocked' → a report that a harness guard refused an action Handler
  // wanted to take. A reply to one is optional, a dismiss is what retires it
  // (`handler:dismiss`), and the bridge never sends choices for one.
  final String? kind;

  /// The quick choices to render as a decision card, or null for a plain
  /// free-text row. Never empty — see [HandlerEscalationChoice.listFromWire]
  /// for every reason this is null. [draftReply] is populated either way, so
  /// the free-text sheet is unaffected by its presence.
  final List<HandlerEscalationChoice>? choices;

  /// The session did NOT stop for this one — an ASK, raised on a pass that had
  /// already replied to the agent, so the work went on and the user answers
  /// when they can. False is what every row before this field meant.
  ///
  /// Hand-mirror of `OpenEscalationWire.nonBlocking` (`bridge/src/protocol.ts`)
  /// and `OpenEscalationSchema` (`bridge/src/handler/session-store.ts`), and
  /// spelled the same way round for the same reason: absent reads as blocking,
  /// which is the safe answer on a row that predates the field and on one an
  /// older bridge stripped it from.
  ///
  /// This is the GATED value, not the raw one. `HandlerService` clears it on
  /// every emission for a session whose snapshot did not advertise `askAnswer`,
  /// because a bridge can re-emit the field faithfully off a record a newer
  /// bridge wrote while having no verb that answers one.
  final bool nonBlocking;

  /// Backlog ids the answer does not gate — what the agent is still working on
  /// while the question stands. A claim to be re-derived against the owning
  /// session's live backlog at render time, never a count to be trusted: an id
  /// that has since finished costs a smaller number and never a wrong one.
  final List<String> unblocked;

  /// The tap-to-answer options on an ask, or null for one answerable only in
  /// the user's own words. Never empty — see [HandlerAskOption.listFromWire].
  /// Cleared alongside [nonBlocking] by the capability gate, so the two can
  /// never disagree about whether a tap has anywhere to go.
  final List<HandlerAskOption>? askOptions;

  const HandlerEscalation({
    required this.escalationId,
    required this.terminalId,
    required this.question,
    required this.reasoning,
    required this.draftReply,
    required this.urgency,
    this.floorRule,
    required this.at,
    this.kind,
    this.choices,
    this.nonBlocking = false,
    this.unblocked = const [],
    this.askOptions,
  });

  /// The same escalation with its card withdrawn, still answerable in the
  /// user's own words. This is the fallback for every situation where a one-tap
  /// would be unsafe but the question is still open — degrading to the
  /// free-text row the app has always had, never to an unanswerable row.
  HandlerEscalation withoutChoices() => HandlerEscalation(
    escalationId: escalationId,
    terminalId: terminalId,
    question: question,
    reasoning: reasoning,
    draftReply: draftReply,
    urgency: urgency,
    floorRule: floorRule,
    at: at,
    kind: kind,
    nonBlocking: nonBlocking,
    unblocked: unblocked,
    askOptions: askOptions,
  );

  /// The same escalation with the ask half rewritten, for the one caller that
  /// has to: `HandlerService`'s capability gate, which downgrades a row whose
  /// session cannot be told the answer. Only the ask fields are settable —
  /// everything else rides through — because nothing else has ever needed
  /// changing after a parse, and a parameter nobody passes is a field a future
  /// rebuild can silently drop.
  ///
  /// [askOptions] cannot be cleared by passing null (that is indistinguishable
  /// from omitting it), so [clearAskOptions] exists and the two must never be
  /// combined. Coverage that every wire field is carried is structural: see
  /// `app/test/models/handler_escalation_mirror_gate_test.dart`.
  HandlerEscalation copyWith({
    bool? nonBlocking,
    List<String>? unblocked,
    List<HandlerAskOption>? askOptions,
    bool clearAskOptions = false,
  }) => HandlerEscalation(
    escalationId: escalationId,
    terminalId: terminalId,
    question: question,
    reasoning: reasoning,
    draftReply: draftReply,
    urgency: urgency,
    floorRule: floorRule,
    at: at,
    kind: kind,
    choices: choices,
    nonBlocking: nonBlocking ?? this.nonBlocking,
    unblocked: unblocked ?? this.unblocked,
    askOptions: clearAskOptions ? null : (askOptions ?? this.askOptions),
  );

  HandlerEscalationChoice? choiceById(String choiceId) {
    for (final c in choices ?? const <HandlerEscalationChoice>[]) {
      if (c.choiceId == choiceId) return c;
    }
    return null;
  }

  /// Parses one entry of a status snapshot's per-session `escalations` array.
  /// The wire entry has no terminalId (it is nested under its session), so the
  /// owning session's id is passed in.
  static HandlerEscalation? fromWire(String terminalId, dynamic json) {
    if (json is! Map) return null;
    final escalationId = json['escalationId'];
    final question = json['question'];
    final reasoning = json['reasoning'];
    final draftReply = json['draftReply'];
    final urgency = json['urgency'];
    final at = json['at'];
    if (escalationId is! String ||
        question is! String ||
        reasoning is! String ||
        draftReply is! String ||
        urgency is! String ||
        at is! num) {
      return null;
    }
    final floorRule = json['floorRule'];
    if (floorRule != null && floorRule is! String) return null;
    final kind = json['kind'];
    if (kind != null && kind is! String) return null;
    final nonBlocking = json['nonBlocking'];
    final unblocked = json['unblocked'];
    return HandlerEscalation(
      escalationId: escalationId,
      terminalId: terminalId,
      question: question,
      reasoning: reasoning,
      draftReply: draftReply,
      urgency: urgency,
      floorRule: floorRule as String?,
      at: at.toInt(),
      kind: kind as String?,
      choices: HandlerEscalationChoice.listFromWire(
        json['choices'],
        kind: kind,
      ),
      // The three ask fields DEGRADE rather than reject, unlike the `floorRule`
      // and `kind` arms above: a wrong-typed value here costs the user a
      // rendering nicety, and dropping the row over it would cost them the
      // question. False, empty and null are each what a bridge predating the
      // field says, so the conservative reading and the compatible one are the
      // same value.
      nonBlocking: nonBlocking is bool ? nonBlocking : false,
      unblocked: unblocked is List
          ? [
              for (final id in unblocked)
                if (id is String) id,
            ]
          : const [],
      askOptions: HandlerAskOption.listFromWire(json['askOptions']),
    );
  }
}

/// One snapshot the bridge took before injecting a flagged reply, and the undo
/// it offers. Mirrors `HandlerSnapshotWire` (`bridge/src/protocol.ts`).
///
/// Project-scoped rather than nested under a session: the offer outlives the
/// session that took it, and a wrapped-up session is when it matters most.
class HandlerSnapshot {
  final String snapshotId;

  /// The supervised slot the flagged reply was injected into.
  final String terminalId;
  final int at;

  // 'reset_hard' | 'force_push' | 'rm_rf' | 'git_clean'
  final String action;

  /// The command segment that tripped the floor.
  final String trigger;

  /// One line naming what was actually saved.
  final String summary;

  // 'available' | 'undone' | 'failed'
  final String state;

  /// Why the last undo attempt failed. Present only while [state] is 'failed'.
  final String? detail;

  const HandlerSnapshot({
    required this.snapshotId,
    required this.terminalId,
    required this.at,
    required this.action,
    required this.trigger,
    required this.summary,
    required this.state,
    this.detail,
  });

  /// 'failed' is undoable on purpose — the bridge treats a failed attempt as
  /// retryable, and an undo that could not run is not an undo that must not.
  /// A state a newer bridge invented is NOT offered: a tap that quietly does
  /// nothing is worse than no tap at all.
  bool get undoable => state == 'available' || state == 'failed';

  bool get undone => state == 'undone';

  /// Parses one entry of the status replay, or the flat advert envelope — the
  /// two carry the same fields, so this is the single parse site for both.
  static HandlerSnapshot? fromWire(dynamic json) {
    if (json is! Map) return null;
    final snapshotId = json['snapshotId'];
    final terminalId = json['terminalId'];
    final at = json['at'];
    final action = json['action'];
    final trigger = json['trigger'];
    final summary = json['summary'];
    final state = json['state'];
    if (snapshotId is! String ||
        terminalId is! String ||
        at is! num ||
        action is! String ||
        trigger is! String ||
        summary is! String ||
        state is! String) {
      return null;
    }
    final detail = json['detail'];
    return HandlerSnapshot(
      snapshotId: snapshotId,
      terminalId: terminalId,
      at: at.toInt(),
      action: action,
      trigger: trigger,
      summary: summary,
      state: state,
      detail: detail is String ? detail : null,
    );
  }
}

/// One outcome group of a wrap-up — every item the session left in that state,
/// sampled. Mirrors `HandlerWrapUpWire.outcomes` (`bridge/src/protocol.ts`).
class HandlerWrapUpOutcome {
  // 'done' | 'failed' | 'blocked' | 'skipped'
  final String status;

  /// The TRUE count [items] was sampled from. Kept rather than a second `more`
  /// field for the reason the bridge keeps it that way: two numbers that must
  /// agree are two numbers that can disagree.
  final int total;
  final List<String> items;

  const HandlerWrapUpOutcome({
    required this.status,
    required this.total,
    required this.items,
  });

  int get more => total - items.length;

  static const _statuses = {'done', 'failed', 'blocked', 'skipped'};

  static HandlerWrapUpOutcome? fromWire(dynamic json) {
    if (json is! Map) return null;
    final status = json['status'];
    final total = json['total'];
    final itemsJson = json['items'];
    if (status is! String ||
        !_statuses.contains(status) ||
        total is! num ||
        itemsJson is! List) {
      return null;
    }
    return HandlerWrapUpOutcome(
      status: status,
      total: total.toInt(),
      items: [
        for (final i in itemsJson)
          if (i is String) i,
      ],
    );
  }
}

/// The morning-after report of one finished session. Mirrors
/// `HandlerWrapUpWire` (`bridge/src/protocol.ts`), which is hand-mirrored in
/// turn from `WrapUpRecord` (`bridge/src/handler/wrap-up.ts`) — nothing checks
/// the wire→Dart hop, so a field renamed there fails here as a card that draws
/// nothing rather than as a parse error.
///
/// The count of undos still open is deliberately NOT a field: it outlives the
/// record, so a frozen copy becomes a lie both when an undo is taken after the
/// wrap-up and when a re-arm retires the offers outright. It is derived from
/// [HandlerState.snapshots] at render time instead. The blocked-report count
/// and reasons ARE frozen here, because they die with the session — the bridge
/// drops its escalations on disarm and nothing can re-derive them.
class HandlerWrapUp {
  final String wrapUpId;

  /// The supervised slot the session ran in.
  final String terminalId;
  final int at;
  final String goal;
  final List<HandlerWrapUpOutcome> outcomes;
  final int blockedTotal;
  final List<String> blockedReasons;

  const HandlerWrapUp({
    required this.wrapUpId,
    required this.terminalId,
    required this.at,
    required this.goal,
    required this.outcomes,
    required this.blockedTotal,
    required this.blockedReasons,
  });

  /// Null on any shape miss, and an outcome whose `status` this build does not
  /// know is DROPPED rather than thrown: a bridge ahead of the app must cost
  /// one group off a report, never the whole report.
  static HandlerWrapUp? fromWire(dynamic json) {
    if (json is! Map) return null;
    final wrapUpId = json['wrapUpId'];
    final terminalId = json['terminalId'];
    final at = json['at'];
    final goal = json['goal'];
    final outcomesJson = json['outcomes'];
    final blockedTotal = json['blockedTotal'];
    final blockedReasonsJson = json['blockedReasons'];
    if (wrapUpId is! String ||
        terminalId is! String ||
        at is! num ||
        goal is! String ||
        outcomesJson is! List ||
        blockedTotal is! num ||
        blockedReasonsJson is! List) {
      return null;
    }
    final outcomes = <HandlerWrapUpOutcome>[];
    for (final o in outcomesJson) {
      final parsed = HandlerWrapUpOutcome.fromWire(o);
      if (parsed != null) outcomes.add(parsed);
    }
    return HandlerWrapUp(
      wrapUpId: wrapUpId,
      terminalId: terminalId,
      at: at.toInt(),
      goal: goal,
      outcomes: outcomes,
      blockedTotal: blockedTotal.toInt(),
      blockedReasons: [
        for (final r in blockedReasonsJson)
          if (r is String) r,
      ],
    );
  }
}

class HandlerActivityRecord {
  final String recordId;
  final int at;
  final String terminalId;
  // Keep in lockstep with the bridge's ActivityRecord.decision
  // (`bridge/src/handler/config.ts`) and HandlerActivityMessage
  // (`bridge/src/protocol.ts`) — an unlisted value fails at runtime as an
  // unrenderable feed row, never at compile time.
  // 'continue' | 'handle' | 'escalate' | 'armed' | 'goal_edited' |
  // 'item_done' | 'item_blocked' | 'item_skipped' | 'item_failed' |
  // 'instruction_dropped' | 'instruction_authorized' | 'instruction_amended' |
  // 'floor_warning' | 'evidence_rejected' | 'wrapped_up' | 'parked' | 'resumed' |
  // 'asked' | 'ask_rejected' | 'answered'
  final String decision;
  final String reason;
  final String? detail;

  const HandlerActivityRecord({
    required this.recordId,
    required this.at,
    required this.terminalId,
    required this.decision,
    required this.reason,
    this.detail,
  });
}

/// Why this machine will not run Handler. Mirrors the bridge's
/// `HandlerEntitlementWire` (`bridge/src/protocol.ts`), which carries only the
/// REFUSED half of its verdict — so an instance of this EXISTING is the
/// refusal, and there is no allowed case for a reader to check.
enum HandlerEntitlementReason {
  /// The plan this machine is signed in on does not include Handler. The one
  /// refusal the user can lift from inside the app, and so the only one that
  /// carries an upgrade offer.
  notEntitled,

  /// The machine holds credentials whose tier it cannot read — expired,
  /// missing, or a label this bridge does not recognise. Not a paywall: an
  /// upgrade buys nothing here, and offering one would sell a plan the user may
  /// already have.
  unreadable,
}

/// Null for a reason this app has no sentence for, which a newer bridge can
/// send. Deliberately NOT folded into [HandlerEntitlementReason.unreadable]:
/// the two refusals prescribe opposite fixes, so a guess is worse than the
/// generic copy — and worse still is dropping the refusal, which is the silence
/// this whole field exists to end.
HandlerEntitlementReason? handlerEntitlementReasonFromWire(dynamic s) =>
    switch (s) {
      'not_entitled' => HandlerEntitlementReason.notEntitled,
      'unreadable' => HandlerEntitlementReason.unreadable,
      _ => null,
    };

/// The bridge's answer to "can this machine arm Handler at all", present only
/// when the answer is no.
class HandlerEntitlement {
  const HandlerEntitlement({this.reason, this.tier});

  /// Null when the bridge named a reason this app cannot speak to — see
  /// [handlerEntitlementReasonFromWire].
  final HandlerEntitlementReason? reason;

  /// The plan the machine is actually on, when the bridge could read one, so
  /// the upgrade copy can name it instead of talking around it. Absent
  /// alongside [HandlerEntitlementReason.unreadable] by construction: that IS
  /// the case of having no readable tier.
  final String? tier;

  /// Null unless the payload is a refusal object — a `reason` that is not even
  /// a string is malformed, and inventing a gate out of it would block arming
  /// with nothing to say about why.
  static HandlerEntitlement? fromWire(dynamic json) {
    if (json is! Map || json['reason'] is! String) return null;
    final tier = json['tier'];
    return HandlerEntitlement(
      reason: handlerEntitlementReasonFromWire(json['reason']),
      tier: tier is String ? tier : null,
    );
  }
}

/// Immutable app-side view of the bridge's Handler subsystem for one project.
/// The bridge is the source of truth; this is rebuilt from `handler:*`
/// messages and never persisted locally.
class HandlerState {
  /// What an absent per-session judge tool resolves to for PTY slots — the
  /// project's agent tool. Chat slots resolve from their own session entry.
  final String? defaultTool;

  /// The lens ids this project's bridge says it accepts, or null from one that
  /// never said. PRESENCE is the capability signal, the way a session's
  /// `observability` is: null leaves the lens controls inert, and a surface
  /// offers only the ids it also knows, so it can never send one this bridge
  /// would refuse.
  ///
  /// Project-level rather than per session because the surface that needs it
  /// most is the arm sheet, where no session snapshot exists yet.
  final List<String>? lenses;
  final Map<String, HandlerSessionState> sessions; // keyed by terminalId
  final List<HandlerEscalation> escalations;
  final List<HandlerActivityRecord> activity;

  /// Older activity rows exist that [activity] does not hold. Set from the
  /// answer to a `handler:history:request`, which carries a bounded page.
  ///
  /// It has to be RENDERED, not merely carried: a feed showing the newest 50 of
  /// 300 with nothing saying so presents a truncated history as a complete one.
  final bool activityTruncated;

  /// Why this project's activity history could not be fetched, or null.
  ///
  /// A stalled fetch and an empty log are indistinguishable on screen without
  /// it — both render as no rows — so the feed would report a transport failure
  /// as the settled fact that nothing ever happened.
  final String? activityHistoryError;

  /// Whether the activity history is being fetched, or is waiting for the
  /// connection to come up. Lets the feed show a neutral wait instead of an
  /// empty log or an error while nothing could be asked yet.
  final FetchStatus activityFetchStatus;

  /// Undo offers for this project, oldest first. Not keyed by session — they
  /// survive the disarm of the session that took them.
  final List<HandlerSnapshot> snapshots;

  /// Wrap-up reports for this project, oldest first. Project-scoped for the
  /// same reason as [snapshots]: the session each one describes is disarmed by
  /// the time it is read.
  final List<HandlerWrapUp> wrapUps;

  /// Snapshot ids whose `handler:undo` is out and whose result has not come
  /// back yet. The bridge re-states the entry either way, so this only keeps a
  /// second tap from looking live during the round trip.
  final Set<String> pendingUndo;

  /// Instructions whose `handler:instruct` is out and whose extracted items
  /// have not come back, keyed by terminalId, oldest first. Held as the user's
  /// own sentence because that is all there is to hold: the message is
  /// unacknowledged, the bridge mints the ids, and extraction rewrites the text
  /// — so nothing that comes back can be matched to what went out.
  final Map<String, List<String>> pendingInstructions;

  /// Why this machine refuses Handler, or null when it does not. Project-scoped
  /// because entitlement is an account fact rather than a session one, and the
  /// surface that most needs it — the shield over a session that is not armed —
  /// exists precisely where no session state does.
  final HandlerEntitlement? entitlement;

  /// False until this project's first `handler:status`. Before it an empty
  /// [sessions] means "not told yet", not "nothing armed": a fresh service
  /// starts empty, and only a status frame says which sessions are armed.
  final bool heard;

  const HandlerState({
    this.defaultTool,
    this.lenses,
    required this.sessions,
    required this.escalations,
    required this.activity,
    this.activityTruncated = false,
    this.activityHistoryError,
    this.activityFetchStatus = FetchStatus.idle,
    this.snapshots = const [],
    this.wrapUps = const [],
    this.pendingUndo = const {},
    this.pendingInstructions = const {},
    this.entitlement,
    this.heard = true,
  });

  const HandlerState.initial({this.heard = true})
    : defaultTool = null,
      lenses = null,
      sessions = const {},
      escalations = const [],
      activity = const [],
      activityTruncated = false,
      activityHistoryError = null,
      activityFetchStatus = FetchStatus.idle,
      snapshots = const [],
      wrapUps = const [],
      pendingUndo = const {},
      pendingInstructions = const {},
      entitlement = null;

  // Absence of any session is the wire's implicit 'off' — there is no
  // standalone off/on flag now that arming is per-terminal.
  bool get anyArmed => sessions.isNotEmpty;

  int get pendingEscalations =>
      sessions.values.fold(0, (n, s) => n + s.pendingEscalations);

  /// What a badge over the Handler tab counts.
  ///
  /// The larger of the sessions' own tally and the escalation rows actually
  /// held, because the two fill from DIFFERENT frames: a `handler:escalation`
  /// push appends a row without touching any session's `pendingEscalations`
  /// (that only moves on the next `handler:status`), so folding the sessions
  /// alone badges zero over a tab already rendering a NEEDS YOU card. A badge
  /// and the surface it points at must never be able to answer differently
  /// about what is waiting.
  int get escalationBadgeCount => pendingEscalations > escalations.length
      ? pendingEscalations
      : escalations.length;

  // Folded on `at` rather than read off the tail: [escalations] is banded by
  // [compareEscalations], so `.last` is the newest NORMAL one and an urgent row
  // — the only kind anything asking for "the latest" would want to land on —
  // can never be it.
  String? get latestEscalationId {
    HandlerEscalation? newest;
    for (final e in escalations) {
      if (newest == null || e.at >= newest.at) newest = e;
    }
    return newest?.escalationId;
  }

  /// What [terminalId] has in flight, oldest first — empty for a terminal with
  /// nothing outstanding, so no caller needs a null branch to ask.
  List<String> pendingInstructionsFor(String terminalId) =>
      pendingInstructions[terminalId] ?? const [];

  /// This project's state narrowed to the one terminal the focused-session
  /// surfaces show — the Handler tab, and the escalation card the agent panel
  /// floats over the terminal.
  ///
  /// Only those narrow. The service and the bridge engine stay project-wide
  /// — one HandlerService per project, one engine keyed by terminalId — because
  /// escalations, undo offers and wrap-ups all have to keep arriving for
  /// sessions nobody is looking at, and the session kebab's attention row
  /// reads the unnarrowed state to say so.
  ///
  /// [defaultTool] rides through unfiltered: it is the project's judge
  /// fallback, and the session card resolves its judge label against it.
  ///
  /// A null [terminalId] narrows the per-session fields to nothing rather than
  /// to everything: an unresolved focus names no session, and answering it with
  /// the project's whole state would undo the narrowing at exactly that moment.
  ///
  /// [snapshots] and [wrapUps] are the exception, and are narrowed by OWNERSHIP
  /// rather than by focus: both are project-scoped precisely because they
  /// outlive the session that produced them (see their own docs), so filtering
  /// them on terminalId alone hides an undo offer the moment its session
  /// disarms — which for a wrap-up is always, since a wrap-up disarms the
  /// session it reports on. What is kept is this terminal's own plus every
  /// ORPHAN no live session can claim: the narrowing still holds for sessions
  /// that exist, and the account of finished work stays reachable.
  ///
  /// Built through [copyWith] rather than the constructor so a field added to
  /// this class later is CARRIED, not silently reset to its default on the one
  /// surface that reads a narrowed state. Whether it then needs narrowing of
  /// its own is a question a reader gets to see; a blank section is not.
  HandlerState forTerminal(String? terminalId) {
    bool ownedOrOrphaned(String owner) =>
        owner == terminalId || !sessions.containsKey(owner);
    final mine = snapshots.where((s) => ownedOrOrphaned(s.terminalId)).toList();
    final mineIds = {for (final s in mine) s.snapshotId};
    // Filtered against the narrowed offers, not carried whole: a pending id
    // naming a snapshot this state no longer holds marks a row that is not on
    // screen.
    final undo = pendingUndo.where(mineIds.contains).toSet();
    final orphanedWrapUps = wrapUps
        .where((w) => ownedOrOrphaned(w.terminalId))
        .toList();
    if (terminalId == null) {
      return HandlerState.initial().copyWith(
        defaultTool: defaultTool,
        // Project-wide like [defaultTool]: what the bridge accepts does not
        // narrow to a session, and the arm sheet reads it with none named.
        lenses: lenses,
        // Carried for the same reason [defaultTool] is: it describes the
        // project, not the session this narrowing failed to name.
        entitlement: entitlement,
        activityFetchStatus: activityFetchStatus,
        snapshots: mine,
        wrapUps: orphanedWrapUps,
        pendingUndo: undo,
      );
    }
    final session = sessions[terminalId];
    final instructions = pendingInstructions[terminalId];
    return copyWith(
      sessions: session == null ? const {} : {terminalId: session},
      escalations: escalations
          .where((e) => e.terminalId == terminalId)
          .toList(),
      activity: activity.where((a) => a.terminalId == terminalId).toList(),
      snapshots: mine,
      wrapUps: orphanedWrapUps,
      pendingUndo: undo,
      pendingInstructions: instructions == null
          ? const {}
          : {terminalId: instructions},
    );
  }

  HandlerState copyWith({
    String? defaultTool,
    List<String>? lenses,
    Map<String, HandlerSessionState>? sessions,
    List<HandlerEscalation>? escalations,
    List<HandlerActivityRecord>? activity,
    bool? activityTruncated,
    String? activityHistoryError,
    bool clearActivityHistoryError = false,
    FetchStatus? activityFetchStatus,
    List<HandlerSnapshot>? snapshots,
    List<HandlerWrapUp>? wrapUps,
    Set<String>? pendingUndo,
    Map<String, List<String>>? pendingInstructions,
    HandlerEntitlement? entitlement,
    bool clearEntitlement = false,
    bool clearLenses = false,
    bool? heard,
  }) {
    return HandlerState(
      defaultTool: defaultTool ?? this.defaultTool,
      // Clearable because PRESENCE is the capability: a bridge replaced under
      // a live remote session by one that predates the lens announces that
      // only by leaving the key out, and an advert that could only latch on
      // would keep offering chips that bridge silently strips.
      lenses: clearLenses ? null : (lenses ?? this.lenses),
      sessions: sessions ?? this.sessions,
      escalations: escalations ?? this.escalations,
      activity: activity ?? this.activity,
      activityTruncated: activityTruncated ?? this.activityTruncated,
      // Clearable because a retry that succeeds has to be able to take the
      // banner down; a latch-on error would outlive the failure it describes.
      activityHistoryError: clearActivityHistoryError
          ? null
          : (activityHistoryError ?? this.activityHistoryError),
      activityFetchStatus: activityFetchStatus ?? this.activityFetchStatus,
      snapshots: snapshots ?? this.snapshots,
      wrapUps: wrapUps ?? this.wrapUps,
      pendingUndo: pendingUndo ?? this.pendingUndo,
      pendingInstructions: pendingInstructions ?? this.pendingInstructions,
      // Clearable for the same reason: a refusal is lifted by an upgrade or a
      // fresh sign-in, and a gate that only ever latches on would outlive the
      // thing it describes with no frame able to correct it.
      entitlement: clearEntitlement ? null : (entitlement ?? this.entitlement),
      heard: heard ?? this.heard,
    );
  }
}
