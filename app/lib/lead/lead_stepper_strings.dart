// Copy for the pinned needs-you stepper and the question wizard.

String leadStepperPosition(int index, int total) => '$index of $total';

const String kLeadStepperPrevious = 'Previous card';
const String kLeadStepperNext = 'Next card';
const String kLeadStepperCollapse = 'Collapse';
const String kLeadStepperClose = 'Close';
const String kLeadChatAboutThis = 'Chat about this';
const String kLeadAskWithdrawn =
    'The orchestrator took this question back. No answer is needed.';

const String kLeadSomethingElse = 'Something else';
const String kLeadSomethingElseHint = 'Your answer';
const String kLeadWizardBack = 'Back';
const String kLeadWizardNext = 'Next';
const String kLeadWizardReviewButton = 'Review answers';
const String kLeadWizardReviewTitle = 'Check your answers';
const String kLeadWizardChange = 'Change';

String leadWizardStepAria(int step, int total) => 'Step $step of $total';
String leadWizardReviewAria(int total) => 'Review, after $total questions';
