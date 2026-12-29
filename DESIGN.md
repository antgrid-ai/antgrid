---
version: alpha
name: Antgrid
description: The Carbon Design System, applied to a dense command centre for coding agents. Covers the Flutter app and the web service.
colors:
  primary: "#0f62fe"
  light:
    background: "#ffffff"
    layer-01: "#f4f4f4"
    layer-02: "#ffffff"
    layer-03: "#f4f4f4"
    field-01: "#f4f4f4"
    border-subtle-00: "#e0e0e0"
    border-subtle-01: "#c6c6c6"
    border-strong-01: "#8d8d8d"
    text-primary: "#161616"
    text-secondary: "#525252"
    text-helper: "#6f6f6f"
    text-error: "#da1e28"
    text-on-color: "#ffffff"
    link-primary: "#0f62fe"
    interactive: "#0f62fe"
    focus: "#0f62fe"
    button-primary: "#0f62fe"
    button-secondary: "#393939"
    button-tertiary: "#0f62fe"
    button-danger-primary: "#da1e28"
    support-error: "#da1e28"
    support-success: "#24a148"
    support-warning: "#f1c21b"
    support-info: "#0043ce"
  dark:
    background: "#161616"
    layer-01: "#262626"
    layer-02: "#393939"
    layer-03: "#525252"
    field-01: "#262626"
    border-subtle-00: "#393939"
    border-subtle-01: "#525252"
    border-strong-01: "#6f6f6f"
    text-primary: "#f4f4f4"
    text-secondary: "#c6c6c6"
    text-helper: "#a8a8a8"
    text-error: "#ff8389"
    text-on-color: "#ffffff"
    link-primary: "#78a9ff"
    interactive: "#4589ff"
    focus: "#ffffff"
    button-primary: "#0f62fe"
    button-secondary: "#6f6f6f"
    button-tertiary: "#ffffff"
    button-danger-primary: "#da1e28"
    support-error: "#fa4d56"
    support-success: "#42be65"
    support-warning: "#f1c21b"
    support-info: "#4589ff"
typography:
  compact:
    label: { fontFamily: IBM Plex Sans, fontSize: 12px, lineHeight: 16px, fontWeight: 400 }
    helper: { fontFamily: IBM Plex Sans, fontSize: 12px, lineHeight: 16px, fontWeight: 400 }
    control: { fontFamily: IBM Plex Sans, fontSize: 14px, lineHeight: 18px, fontWeight: 400 }
    body: { fontFamily: IBM Plex Sans, fontSize: 14px, lineHeight: 20px, fontWeight: 400 }
    heading: { fontFamily: IBM Plex Sans, fontSize: 14px, lineHeight: 18px, fontWeight: 600 }
    heading-large: { fontFamily: IBM Plex Sans, fontSize: 16px, lineHeight: 22px, fontWeight: 600 }
    title: { fontFamily: IBM Plex Sans, fontSize: 20px, lineHeight: 28px, fontWeight: 400 }
    code: { fontFamily: IBM Plex Mono, fontSize: 12px, lineHeight: 16px, fontWeight: 400 }
  touch:
    label: { fontFamily: IBM Plex Sans, fontSize: 15px, lineHeight: 20px, fontWeight: 400 }
    helper: { fontFamily: IBM Plex Sans, fontSize: 13px, lineHeight: 18px, fontWeight: 400 }
    control: { fontFamily: IBM Plex Sans, fontSize: 17px, lineHeight: 22px, fontWeight: 400 }
    body: { fontFamily: IBM Plex Sans, fontSize: 17px, lineHeight: 22px, fontWeight: 400 }
    heading: { fontFamily: IBM Plex Sans, fontSize: 17px, lineHeight: 22px, fontWeight: 600 }
    heading-large: { fontFamily: IBM Plex Sans, fontSize: 20px, lineHeight: 25px, fontWeight: 400 }
    title: { fontFamily: IBM Plex Sans, fontSize: 28px, lineHeight: 34px, fontWeight: 400 }
    code: { fontFamily: IBM Plex Mono, fontSize: 15px, lineHeight: 20px, fontWeight: 400 }
spacing:
  spacing-01: 2px
  spacing-02: 4px
  spacing-03: 8px
  spacing-04: 12px
  spacing-05: 16px
  spacing-06: 24px
  spacing-07: 32px
  spacing-08: 40px
  spacing-09: 48px
  spacing-10: 64px
rounded:
  none: 0px
  tooltip: 2px
  toggle: 12px
  pill: 24px
motion:
  fast-01: { duration: 70ms, timingFunction: "cubic-bezier(0.2, 0, 0.38, 0.9)" }
  fast-02: { duration: 110ms, timingFunction: "cubic-bezier(0.2, 0, 0.38, 0.9)" }
  moderate-01: { duration: 150ms, timingFunction: "cubic-bezier(0.2, 0, 0.38, 0.9)" }
  moderate-02: { duration: 240ms, timingFunction: "cubic-bezier(0.2, 0, 0.38, 0.9)" }
  slow-01: { duration: 400ms, timingFunction: "cubic-bezier(0.2, 0, 0.38, 0.9)" }
  slow-02: { duration: 700ms, timingFunction: "cubic-bezier(0.2, 0, 0.38, 0.9)" }
components:
  button-primary:
    backgroundColor: "{colors.primary}"
    textColor: "{colors.light.text-on-color}"
    typography: "{typography.compact.control}"
    rounded: "{rounded.none}"
    padding: "{spacing.spacing-05}"
  button-danger:
    backgroundColor: "{colors.light.button-danger-primary}"
    textColor: "{colors.light.text-on-color}"
    typography: "{typography.compact.control}"
    rounded: "{rounded.none}"
    padding: "{spacing.spacing-05}"
  control-compact:
    height: 32px
    typography: "{typography.compact.control}"
  control-touch:
    height: 44px
    typography: "{typography.touch.control}"
---

# Antgrid design

Antgrid follows the [Carbon Design System](https://carbondesignsystem.com) v11
in the app (`app/`) and the web service (`web/`). The marketing site,
antgrid.ai, has its own look and is not covered.

How to use this file:

1. Follow it for any UI you add or change.
2. Where it is silent, Carbon's own page for that component or pattern decides.
   Sections link to the page they condense.
3. [Where we differ from Carbon](#where-we-differ-from-carbon) lists every
   intended difference. Anything else that differs from Carbon is a defect, even
   if existing screens do it. Do not copy it into new work.
4. A new difference needs the owner's agreement and an entry in that list, in
   the same change.

The values above are for reading and for design tools. Code never copies them:
use `CarbonTheme.of(context)`, `CarbonSpacing`, `CarbonMotion` and `CarbonShape`
in the app, and Carbon's Sass tokens or `--cds-*` properties on the web.
`app/test/design/design_md_test.dart` fails when the values here and the app's
disagree.

## Overview

Antgrid is where a developer watches and steers several coding agents at once,
from a desktop or a phone. It should feel like a command centre, not a web
dashboard.

- **The agent's output is the main view.** Files, Git, preview and settings
  support it and stay quieter than it.
- **Dense and quick to scan.** Prefer rows over cards, and one line over two.
- **Attention is spent carefully.** Colour and motion mean something is
  happening or someone is needed. At rest, the screen is grey.
- **Every action is reachable by keyboard** on desktop and by thumb on a phone.

## Colors

[Carbon: color](https://carbondesignsystem.com/elements/color/overview/)

- **Use a role, never a hex value.** A role keeps its meaning in every theme:
  `support-success` means success and is not a spare green.
- **Grey carries the layout; blue carries action.** `interactive`,
  `button-primary`, `link-primary` and `focus` mark what can be pressed or is
  selected. Do not use them for decoration.
- **Layers show depth.** Place `layer-01` on `background`, `layer-02` on
  `layer-01`, and so on. Dark themes get one step lighter per layer; light
  themes alternate white and Gray 10. Never put a darker layer on a lighter one
  in a dark theme.
- **Text:** `text-primary` for content, `text-secondary` for supporting text,
  `text-helper` for hints and metadata.
- **Contrast:** 4.5:1 for text, and 3:1 for large text, icons and control edges.
  `support-warning` and `support-success` are fills and icon colours; as text on
  a light layer they fail.
- **Never rely on colour alone.** Pair it with an icon, a shape or words.

The app offers White, Gray 10, Gray 90 and Gray 100. The web uses White and
Gray 100. Following the system means White in light mode and Gray 100 in dark.
Check new UI in at least those two.

### Status

[Carbon: status indicators](https://carbondesignsystem.com/patterns/status-indicator-pattern/)

| Colour | Meaning |
|---|---|
| Red | Failed, or an error that needs fixing |
| Orange | Serious warning |
| Yellow | Warning, or an agent needs you |
| Green | Succeeded, connected, or an answer you have not read |
| Blue | Working or in progress; information |
| Grey | Not started, idle, or finished and read |

- When several statuses share one indicator, show the one that needs the most
  attention.
- If nobody needs to act on a status, use plain text instead of an indicator.
- An agent at rest is grey. Do not put a green check beside every idle session.

## Typography

[Carbon: typography](https://carbondesignsystem.com/elements/typography/overview/)

- **IBM Plex Sans for the interface. IBM Plex Mono for code and data:** file
  contents, diffs, paths, identifiers, ports. The terminal grid has its own face
  (see the differences below).
- **Pick a role by its job, never a size:**

| Role | Use |
|---|---|
| `title` | Page heading |
| `heading-large` | Modal title, large section heading |
| `heading` | Section and row heading |
| `body` | Running text |
| `control` | Text in buttons, fields, menus and rows |
| `label` | Field labels, tags |
| `helper` | Hints, validation text, metadata |
| `code` | Code and data |

- Create hierarchy with role, weight and `text-secondary`. Do not add sizes.
- Text must survive large text settings: let controls grow rather than clip.

## Layout

[Carbon: spacing](https://carbondesignsystem.com/elements/spacing/overview/)

- **Use the spacing scale only.** 8px between related items, 16px inside
  containers and between groups, 24px or more between sections.
- **Share one left edge.** Text, fields and buttons in a column line up. A ghost
  button's *label* lines up with the text above it, so its box hangs into the
  padding.
- **Lists run edge to edge** in their container.

Density follows the platform, not the window width:

| | Compact | Touch |
|---|---|---|
| Used on | Desktop | Phones and tablets, at any width |
| Control height | 32px | 44px |
| Smallest target | 32px (24px for small controls) | 44px |
| Body text | 14px | 17px |

Layout follows the window: a phone shows one page at a time, wider windows show
panes side by side. Breakpoints live in `app/lib/constants/breakpoints.dart`.

## Elevation & Depth

Depth comes from layers and 1px borders, not shadows. Use `border-subtle` to
separate and `border-strong` for the edge of a field. Only things that float
over the page, such as menus and modals, sit above it, and Carbon's components
already draw those. Never add a shadow, glow, blur or gradient of your own.

## Shapes

Corners are square: buttons, fields, tiles, panels, modals and notifications.
The only rounded parts are the ones Carbon rounds itself: tags, toggles, radio
buttons, tooltips and status dots. Do not round anything else to soften it.

## Motion & Micro-interaction

[Carbon: motion](https://carbondesignsystem.com/elements/motion/overview/)

- Use Carbon's *productive* motion: quick and out of the way. 70–110ms for
  hover, press and toggles; 150–240ms for things that open or expand.
- Standard easing for movement, entrance easing for things that appear, exit
  easing for things that leave.
- Never make anyone wait for an animation.
- Honour the system's reduced-motion setting everywhere, including pulses.
- No ripples, bounces or looping decoration.

## Voice & Content Strategy

[Carbon: content](https://carbondesignsystem.com/guidelines/content/overview/)

- **Sentence case everywhere**, including section labels, buttons, tabs and
  menus. No title case and no all caps.
- **Buttons say what happens:** verb and noun, such as "Delete session". One
  verb is enough for common actions: Cancel, Close, Add, Save.
- **Say only what the reader could not guess.** Cut whatever the heading, the
  button or the screen already tells them. Keep any consequence they would not
  expect, such as "Unmerged work is kept".
- **Errors say what failed, then what to do.** Never show a raw exception, an
  error code or a class name.
- Short words, present tense, contractions are fine. Avoid "please", "sorry" and
  exclamation marks.
- Use the same word for the same thing throughout the product.

## Components

Use a Carbon component before composing your own. App components come from
`packages/carbon_flutter`, with shared compositions in `app/lib/widgets/`
(`carbon_*.dart`). Web components are in `web/src/ui/carbon.tsx`.

### Buttons

[Carbon: button](https://carbondesignsystem.com/components/button/usage/)

| Kind | Use |
|---|---|
| Primary | The main action. At most one per screen; a modal or side panel may have its own |
| Secondary | Only next to a primary, for the negative side: Cancel, Back |
| Tertiary | Other actions of real importance, alone or beside a primary |
| Ghost | The quietest actions: toolbars, rows, supplementary actions |
| Danger | Destroys or stops something. Danger primary when that is the main action, danger tertiary or ghost when it is one of several |

- Not every screen needs a primary button. A screen for reading or browsing uses
  tertiary and ghost.
- **Order:** on a page or in a card, buttons align left with the primary first.
  In a modal or wizard they align right with the primary last. When stacked,
  the primary is on top.
- Never use two primaries together, or a secondary without a primary.
- When several cards wait for an answer, one holds the primary: the one shown in
  the needs-you stack, otherwise the newest in the chat. The others, and the
  composer's Send key, step down: primary to tertiary, secondary to ghost,
  danger to danger tertiary.
- For three actions with a destructive one, use primary, tertiary and danger
  tertiary. Put more than three in a menu.
- Labels align left and wrap rather than truncate. An icon goes after the label,
  and only when it helps.
- An icon-only button needs a tooltip and an accessible name.

### Links and disclosure

[Carbon: link](https://carbondesignsystem.com/components/link/usage/)

- **A link goes somewhere. A button does something.**
- Links inside a sentence are underlined; standalone links are not. The text
  names the destination, never "click here".
- Show/hide is a ghost button in the text colour with a chevron: down when
  closed, up when open. In the app, use `CarbonDisclosureButton`.
- Trees and the sidebar are different: a leading chevron, right when closed and
  down when open.

### Rows and tables

- With one or two row actions, show them as ghost buttons or icon buttons. With
  three or more, use an overflow menu (⋮). It may appear on hover on desktop; on
  touch it is always visible.
- A row action is never primary.
- Align statuses in their own column so they can be scanned.

### Forms

[Carbon: forms](https://carbondesignsystem.com/patterns/forms-pattern/)

- Every field has a visible label above it, one to three words, with no colon.
  A placeholder is not a label.
- Mark only the exception: "(optional)" when most fields are required,
  "(required)" when most are optional.
- Choose the control by the choice: checkbox for several, radio buttons for one
  of a few, dropdown for more than five, toggle for a setting that applies at
  once.
- Validate when the field loses focus. Put the error under the field and say how
  to fix it. Server errors also get an inline notification above the buttons.
- Sign-in and other single-column pages centre the column, not its text.

### Modals

[Carbon: modal](https://carbondesignsystem.com/components/modal/usage/)

- Use one only for a short task or a decision that must be made now. Prefer
  working on the page.
- The title is the action: "Delete session", not "Are you sure?". The button
  repeats that verb; never "OK" or "Yes".
- Destructive or irreversible actions use a danger modal that opens with focus
  on Cancel. In the app, use `showCarbonConfirm`.
- Never open a modal from a modal. Ask in place instead: put the question where
  the control was, or make it the open modal's content.

### Notifications

[Carbon: notifications](https://carbondesignsystem.com/patterns/notification-pattern/)

- **Inline**, beside what it concerns, for anything that stays true until it is
  dealt with. It does not time out.
- **Toast** for a brief result the user can miss. One or two lines, a close
  button, and it times out.
- A toast with an action button stays until it is dismissed. One action only.
- Title: what happened, without a full stop. Body: what to do, without repeating
  the title.
- Do not notify about something the screen already shows.

### Empty, loading and disabled

[Carbon: empty states](https://carbondesignsystem.com/patterns/empty-states-pattern/),
[loading](https://carbondesignsystem.com/patterns/loading-pattern/),
[disabled states](https://carbondesignsystem.com/patterns/disabled-states/)

- **Empty:** a heading that says what goes here, a line on how to start, and one
  action. Use a tertiary button if the screen already has a primary or shows
  several empty areas.
- **Empty, loading and failed are three different states.** Never show "nothing
  here" while loading or after a failure.
- **Loading:** inline loading for one control or area, a skeleton for content
  whose shape is known, a progress bar when progress is measurable. Cover the
  whole screen only when nothing else can be used.
- **A button that is working** says so and cannot be pressed twice.
- **Disabled** means unavailable for now. If the reason is not obvious, say it
  nearby. If a control will never apply, leave it out.

### Tags and tooltips

- A tag labels or filters. It is not a button or a link to another page.
- A tooltip names a control. It never holds information needed to finish the
  task, and touch users will not see it.

### Accessibility

[Carbon: accessibility](https://carbondesignsystem.com/guidelines/accessibility/overview/)

- Everything works by keyboard, in reading order, with Carbon's focus ring
  visible.
- Every control has an accessible name, and every state shown by icon or colour
  is also announced.
- Closing a menu or modal returns focus to where it was.

## Where we differ from Carbon

These are deliberate. Do not "fix" them, and do not extend them to other places.

| Difference | Where | Why |
|---|---|---|
| Touch controls are 44px, with Apple's text sizes (body 17px) | App, phones and tablets | Matches what phone users expect. Carbon has no touch sizing |
| Controls default to 32px, not Carbon's 48px | App, desktop | Density |
| The user can pick the accent: blue, cyan, teal, green, purple or magenta | App | Personal choice. Only interactive roles change; status and information colours do not |
| JetBrains Mono in the terminal grid | App | The terminal needs a face without ligatures that keeps every cell aligned |
| Replies in the chat transcript use 16px text on a 24px line | App, desktop | Replies are read, not scanned |
| Small status dots without a visible label; a pulse means working, connecting or needs you | App, dense rows | Carbon's icons are too large there. Each has a spoken label or a label beside it, and "finished" is a hollow ring |
| Toasts appear at the bottom | App | The top holds the title bar and session controls |
| A toast that only points to a session has no button: the card is pressable and times out | App | Several agents finishing at once would otherwise fill the toast queue |
| A text action directly under left-aligned text can look like a link while being announced as a button | App (`CarbonLink` with `button: true`), web (`ActionButton`) | A ghost button there looks misaligned at rest. Not for show/hide |
| Empty screens centre their content instead of aligning it left | App (`CarbonEmptyState`) | An empty pane has no other content to line up with |
| Confirmations are a centred card on phones | App | A yes/no question should not take over the screen. Forms still go full screen |
| GitHub, Google and Password are three equal buttons in a row, with centred labels | App sign-in | Three equal choices |
| "Continue with Apple" follows Apple's design | App sign-in | Apple requires it |
| Window buttons follow the operating system | App, desktop | They belong to the platform |
| A reply's ⋮ menu may hold only two actions, Copy and one correction. Copy alone is a plain button | App, Orchestrator chat | A reply's corrections stay in one place, whatever their number |
| Swipe and long-press actions on Git rows | App, phones | Speed. Never the only way to do something |
| The logo and agents' logos keep their own colours | App and web | They are brand marks. Antgrid's orange (`#D2542A`) belongs to the logo and is never an interface colour |

Smaller differences inside a Flutter component, such as how a label wraps, are
recorded in `packages/carbon_flutter/doc/deviations.md`.

## Do's and Don'ts

**Do**

- Start from a Carbon component and its usage page.
- Give each screen one clear main action, or none.
- Check light and dark, compact and touch, large text, and keyboard.
- Design the empty, loading, failed and long-content states with the main one.

**Don't**

- Don't hard-code a colour, size or font.
- Don't use Material widgets or `Icons.*` for anything visible in the app.
- Don't add cards, shadows, gradients or rounded corners to make a screen feel
  designed.
- Don't use colour, motion or a badge where nobody needs to act.
- Don't copy a nearby screen without checking it against this file.

---

Condensed from the [Carbon Design System](https://github.com/carbon-design-system/carbon-website)
guidelines, © IBM Corp., Apache License 2.0. Antgrid is not affiliated with or
endorsed by IBM. The file format is [DESIGN.md](https://github.com/google-labs-code/design.md).
