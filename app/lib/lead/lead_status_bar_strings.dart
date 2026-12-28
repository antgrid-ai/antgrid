import 'lead_strings.dart' show kLeadDecisionsTitle;

/// Counts in the status bar under the chat. A part with nothing in it is left
/// out, so the bar reads as what there is to look at.
String leadStatusNeedYou(int n) => n == 1 ? '1 needs you' : '$n need you';
String leadStatusWorking(int n) => '$n working';
String leadStatusWaiting(int n) => '$n waiting';
String leadStatusToReview(int n) => '$n to review';
String leadStatusAnswered(int n) => '$n answered';

String leadStatusShowNeedYouAria(int n) =>
    n == 1 ? 'Show the card that needs you' : 'Show the $n cards that need you';

/// Leads the counts while the orchestrator is not running, since nothing
/// queued starts until it is.
const String kLeadStatusPaused = 'Orchestrator paused';

const String kLeadStatusSeparator = ' · ';

String leadStatusUpNext(int n) => '$n up next';
String leadStatusSuggested(int n) => '$n suggested';
String leadStatusDecisions(int n) => '$kLeadDecisionsTitle · $n';
