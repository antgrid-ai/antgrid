# Changelog

## 0.1.0 (unreleased)

Initial release. Exercised with `flutter test` and built as a Windows desktop
gallery only; see "Verification status" in `doc/coverage.md`.

### Foundations

- Carbon v11 semantic color roles with the White, Gray 10, Gray 90 and Gray 100
  themes, explicit compact and touch density, density-resolved typography
  (IBM Plex Sans and Mono bundled), spacing, size, border and motion tokens,
  layer helpers, bundled Carbon icons as path data, and overridable
  localizations.
- `CarbonThemeData.touchTarget` (default 48) sets the touch-density control
  height, small control height and minimum target in one place, so a host can
  follow a 44 pt guideline without per-component overrides.
- `CarbonTheme`, `CarbonLayer`, `CarbonLayerSurface` and `CarbonScopeRelay`
  for scoping theme, density and layer context, including into Navigator
  routes.
- `CarbonIndicatorClock`, a shared ten-steps-a-second clock for looping
  indicators; a `CarbonSpinner` up to 32px follows it, and a larger one moves
  at the display rate.
- `CarbonContrast` for WCAG contrast checks of built-in and custom palettes.
- `CarbonLicenses.register()` for the bundled font and icon notices.
- Icons `branch`, `calendar`, `launch`, `menu`, `play` and `renew` join the
  bundled set.
- Icons `idea` and `document` join the bundled set.
- Icons `circleDash`, `inProgress`, `incomplete`, `pendingFilled`,
  `undefinedFilled`, `unknownFilled`, `warningAltInvertedFilled` and
  `warningSquareFilled` join the bundled set.
- Icons `send`, `stopFilled`, `terminal`, `chat`, `code`, `screen`, `serverDns`,
  `folder`, `folderAdd`, `fork`, `folderShared` and `laptop` join the bundled
  set (still @carbon/icons 11.92.0).

### Primitives

- `CarbonInteraction` (focus, hover, press, keyboard activation, semantics),
  `CarbonFocusRing`, `CarbonFieldFrame` and `CarbonFieldBox`,
  `CarbonAnchoredPopup` with `CarbonPopupController`, and `CarbonOption`.
- `CarbonFieldFrame.announceError` keeps an error as a polite live region
  for fields whose status line already carries one (Search uses it).
- `CarbonFieldBox.paddingX` (16 px text inset), `hoverable` (no hover fill for
  text input and search) and `startPadding`, the last two also on
  `CarbonActionFieldBox`, and `expanded` (an open list box
  draws a `border-subtle` bottom rule).
- `CarbonFieldAction.pressedFill` with `CarbonFieldActionPress` (`selected` or
  `active`) for the fill of a pressed field action.
- `CarbonAnchoredPopup.dismissedByPointer` tells a control whether the press
  it is about to act on only closed a popup, since an outside tap passes
  through to what lies under it.
- `CarbonInteraction.onPressedChange` reports the pressed state, for a host
  that paints the press beyond the control's own box.

### Components

- Button: `CarbonButton` (seven kinds, icon-only with tooltip, five sizes,
  busy, optional `minWidth`; `iconSize` and `hoverFill` on icon-only buttons)
  and `CarbonButtonSet`, whose end-aligned row buttons are at least 196 px columns.
- Text input: `CarbonTextInput` with single-line, password and multiline
  variants, clear and reveal actions, and a counter.
- Form: `CarbonForm`, `CarbonFormSection`, `CarbonFormActions`,
  `CarbonFormController` (focus the first invalid field) and
  `CarbonFormFieldRegistrar`, whose optional `announcement` is spoken when
  the first invalid field already has focus.
- Search: `CarbonSearch` with host-fed busy, error and result count.
- Select: `CarbonSelect`.
- Dropdown: `CarbonDropdown` and the searchable `CarbonComboBox`.
- Checkbox: `CarbonCheckbox` (including indeterminate, and `invalid` for a border without a message of its own) and
  `CarbonCheckboxGroup`.
- Toggle: `CarbonToggle` with a busy state.
- Tabs: `CarbonTabs` (line and contained, automatic and manual activation,
  overflow scrolling) and `CarbonTabPanels`.
- Content switcher: `CarbonContentSwitcher`.
- Menu: `CarbonMenu` (optional `rowHeight` and `border`) with items, check
  items, radio groups, groups, dividers and submenus, and `CarbonContextMenu`.
- Menu button: `CarbonMenuButton`, `CarbonOverflowMenu` and
  `CarbonSplitButton`.
- Modal: `CarbonModal` (informational, confirmation, form) presented with
  `showCarbonModal` and pluggable `CarbonModalPresentation`s.
- Tooltip: `CarbonTooltip`.
- Notification: `CarbonNotification` (title, subtitle or both, as in
  Carbon), `CarbonToast`, `CarbonToastController` and `CarbonToastOverlay`.
- Loading: `CarbonLoading`, `CarbonLoadingOverlay` and `CarbonSpinner`.
- Inline loading: `CarbonInlineLoading`.
- Breadcrumb: `CarbonBreadcrumb` with `CarbonBreadcrumbItem` links, a plain
  current page and an optional trailing slash.
- Tag: `CarbonTag` (read-only, dismissible, selectable, operational).
- Contained list: `CarbonContainedList`, `CarbonContainedListSliver` and
  `CarbonContainedListRow` (optional `disabled`).
- Data table: `CarbonDataTable` with `CarbonDataTableColumn` and
  `CarbonDataTableRow` for static rows (sizes, fixed or flexible columns,
  end alignment, row hover, empty state). `CarbonDataTableRow.selected` fills a
  row with the selected layer colours; `CarbonDataTableRow.expansion` shows
  host-owned content below a row's cells.
- Link: `CarbonLink` (small, medium, large; inline; optional trailing icon;
  disabled), also used for breadcrumb links, which now announce as links
  rather than buttons.
- Status icon: `CarbonStatusIcon` and `CarbonStatusKind` (error, warning,
  success, info); notifications now draw their leading icon through it.
- Icon indicator: `CarbonIconIndicator` and `CarbonIconIndicatorKind`, Carbon's
  twelve status glyphs at one size with a secondary label, or icon-only with
  the label as a tooltip.
- Button: `expanded` on `CarbonButton` and `CarbonButton.iconOnly` announces
  the expanded or collapsed state of a disclosure control.
- Button: `maxLines` on `CarbonButton` and `CarbonMenuButton` clamps the label
  with an ellipsis.
- Button: `leading` on `CarbonButton` and `CarbonMenuButton` draws a small
  non-interactive mark, such as a status dot, before the label.
- Button: `neutral` on `CarbonButton` and `CarbonMenuButton` draws a ghost
  label in the primary text colour, as Carbon colours an inline dropdown's
  trigger.
- Menu button: `triggerSemanticLabel` names the trigger separately from the
  open menu.
- Contained list: `CarbonContainedListRow.content` shows free-form,
  non-interactive content in place of the title and secondary text; `title`
  remains the accessible name.
- Notification: `CarbonNotificationAction.onPressed` may be null, which
  disables the action.
- Notification: the default ghost action is drawn as a `CarbonLink` announced
  as a button, so its text lines up with the message; a tertiary action is
  still a button (deviation C15-action-link).
- Link: `button` on `CarbonLink` announces a link-styled control that acts in
  place as a button.
- Link: `expanded` on `CarbonLink` announces whether the content it shows or
  hides is open.
- Dropdown: `semanticLabel` is the accessible name when `label` is null
  (Carbon `titleText` with `hideLabel`), as on the combo box.
- Button: `flushStart` on a ghost `CarbonButton` shifts it back by its inline
  padding, so its label lines up with the text above it (deviation
  C01-flush-start).
- Menu: `preferAbove` on `CarbonMenu`, `CarbonMenuButton`, `CarbonOverflowMenu`
  and `CarbonComboBox` opens the popup above the trigger when it fits (Carbon
  `menuAlignment` top, `direction: top`).
- Overflow menu: `CarbonOverflowMenu.icon` replaces the default dots (Carbon
  `renderIcon`).
- Combo box: `semanticLabel` is the accessible name when `label` is null (Carbon
  `titleText` with `hideLabel`); `listMinWidth` and `listMaxWidth` clamp the
  option list width.
- Menu: `CarbonMenuRadioGroup` shows `CarbonOption.description` in the trailing
  hint slot and announces it.
- Notification: `CarbonNotification` and `CarbonToast` take `closeLabel`, the
  close button's accessible name (default: localized "Close notification").
- Toggle: the visible label is part of the tap target and shares one semantics
  node with the switch, as upstream's `<label htmlFor>` does.
- Contained list: a null `label` on `CarbonContainedList`,
  `CarbonContainedList.builder` and `CarbonContainedListSliver` draws no header
  (the host supplies its own heading, including for assistive technology).
- Contained list: `CarbonContainedListRow.onLongPress`; a long-press no longer
  also runs `onPressed` on release. `cancelOnLongPress` (also on
  `CarbonInteraction`) claims the hold without exposing a long-press action.
- Text input: `CarbonTextInput.bare` renders only the editable text (no fill,
  border, outline, label, helper or counter) for hosts that draw their own frame.
- `CarbonButton.trailingLabel` draws a count or short note at the trailing end
  of the label (the spinner takes its place when busy), and `CarbonSplitButton`
  gains `expand`, `busy` and `trailingLabel` (deviations C12-expand,
  C12-trailing-label, C12-busy).
- `CarbonMenu.defaultMinWidth`/`defaultMaxWidth` name the menu width policy;
  `CarbonSplitButton` pins its root menu and keeps submenus on those defaults.

### Interaction-state fixes

- Inside a `SelectionArea`, buttons, links and option list rows show their
  own cursor over their labels instead of the text I-beam.
- Text input and search paint selection handles in `text-primary` (Material and
  iOS), show a not-allowed cursor when disabled, and build their selection
  toolbar from Carbon colours instead of the host's Material theme. The
  multi-line text area no longer takes the host's `ScrollbarTheme`.
- A field box enabled under a resting pointer shows its hover fill at once, and
  a warning no longer insets the action hover fill.
- Controls show the keyboard focus ring on phones and tablets once a mouse is
  connected, and a control enabled under a resting pointer is hovered at once.
- The focus ring follows `:focus-visible`: focus that lands after a pointer
  press (a menu closed with the mouse returning focus to its trigger) shows no
  ring until a key is pressed, while a control ringed from the keyboard keeps
  its ring when clicked.
- A press already in flight when `CarbonLoadingOverlay` starts loading is
  cancelled instead of activating the covered control.
- Contained list rows hover and press on the content cell only, so hovering a
  trailing action leaves the content at rest, and the selection bar stays
  visible while a selected row is pressed.
- Notification links take `link-inverse` and `link-inverse-hover` in high
  contrast, and the high-contrast close icon is `icon-inverse`.
- The modal close button hovers with `layer-hover`, and the modal body draws no
  host scrollbar.
- A pressed tab takes focus and the focus outline at once; the disabled
  contained label colour is recorded under C09-visuals.
- An open overflow trigger keeps its layer fill under hover and press, a
  danger menu row shows the danger fill while touch-pressed, and a tall menu no
  longer takes the host's Material scrollbar.
- A tooltip times its touch long press from raw pointer events, so the pressed
  fill of an icon-only button or a truncated menu row starts at pointer down.
- Select, dropdown and combo box lists fill a row with `layer-hover` only
  while the pointer is over it (never for a selected row opened by click or
  touch), clear the fill when the pointer leaves or moves onto a disabled row,
  keep the hover fill under a keyboard highlight and on a pressed selected
  row, show a not-allowed cursor on disabled rows, size the checkmark and
  error icons from the theme, and draw no host scrollbar. A dropdown with a
  committed value drops its trigger outline while open, an outside click blurs
  select and dropdown like the combo box, and the combo box selection handles
  use `text-primary`.
- Text fields no longer take the host's `InputDecorationTheme`: a host with
  outlined or filled fields drew a second, rounded box inside Carbon's.
- The option list drops its 1 px frame for Carbon's `0 2px 6px` shadow and is
  exactly 5.5 rows tall. A hovered or selected row filled over the frame and
  erased its sides.
- A hovered content switcher segment fills inside the frame, so an end
  segment keeps its outer edge, while a selected or focused one covers it as
  in Carbon. Contained tabs draw their rule on the leading edge, with none
  beside the selected tab. A bordered menu insets its rows inside the frame.
  Option-list rules are hidden beside the keyboard-highlighted row and the
  row under the pointer.
- A long touch press that opens a tooltip cancels the press, so it no longer
  also activates the icon-only button, menu row or tag under it.
- The text field selection toolbar takes the field's Carbon theme, so it is
  Gray 100 in a dark app rather than the default White.
- Controls activate only when the pointer is released over them, so a press
  dragged onto the next menu row, or off a button, activates nothing.
- An open combo box thins its focus outline to 1 px while a row is
  highlighted.
- Tertiary and danger tertiary buttons keep the focus fill and the inner focus
  ring through hover and press, a button set drops its separator beside a
  focused button and draws the disabled separator before a disabled one, and
  selectable and operational tags keep their border under the hover fill.
- The read-only toggle keeps its full-size handle, a disabled or read-only
  checkbox or group shows its helper text instead of the error, and the close
  button of a high-contrast tag focuses with `focus-inverse`.
- A small tag no longer draws its custom icon, as in Carbon, where the 16 px
  glyph filled the 18 px pill and met its border.
- A pressed side nav row fills its whole width, under its marks and actions
  as well as its label, as the hover and selected fills already did.
- A hovered or pressed contained list row fills its whole width, under its
  actions and marks too, where Carbon stops at the actions cell; a tap on the
  marks activates the row.

### Gallery

- `example/` gallery covering every family and foundation, with theme,
  density, text scale, direction, reduced motion and width settings, and five
  compositions: settings form, action toolbar, list with row actions,
  searchable picker and confirmation flow.
