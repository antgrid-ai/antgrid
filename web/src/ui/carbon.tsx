// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import type { Child, JSX } from "hono/jsx";
import { formatCount } from "./format.js";

// Carbon's markup for the parts these pages use, so a page names a component
// and never a `cds--` class. The rules behind them are in carbon.scss.

type ButtonLook = {
  /** Carbon allows one `primary` per page. The two quieter dangers are for an
   *  action that a dialog confirms, or that repeats down a table. */
  kind?: "primary" | "secondary" | "tertiary" | "ghost" | "danger" | "danger--tertiary" | "danger--ghost";
  full?: boolean;
};
/** For the action that carries the reader to the next step. */
type Arrow = { arrow?: boolean };
/** For a link that opens a new tab. */
type Launch = { launch?: boolean };

function buttonClass({ kind = "primary", full, arrow, launch }: ButtonLook & Arrow & Launch): string {
  return [
    "cds--btn cds--btn--lg",
    kind.startsWith("danger--") && "cds--btn--danger",
    `cds--btn--${kind}`,
    full && "ab-btn--full",
    arrow && "ab-btn--arrow",
    launch && "ab-btn--launch",
  ]
    .filter(Boolean)
    .join(" ");
}

type Attrs<Tag extends keyof JSX.IntrinsicElements> = Omit<JSX.IntrinsicElements[Tag], "class">;

/** `children` is the label alone: the sign-in scripts read and replace it
 *  through `textContent`. */
export function Button({ kind, full, arrow, children, ...rest }: ButtonLook & Arrow & Attrs<"button">) {
  return (
    <button type="submit" {...rest} class={buttonClass({ kind, full, arrow })}>
      {children}
    </button>
  );
}

export function ButtonLink({ kind, full, launch, children, ...rest }: ButtonLook & Launch & Attrs<"a">) {
  return (
    <a {...rest} class={buttonClass({ kind, full, launch })}>
      {children}
    </a>
  );
}

/** For a form's `onsubmit`: shuts its button and says what is happening. */
export function busyOnSubmit(label: string): string {
  const button = "this.querySelector('button[type=submit]')";
  return `${button}.disabled=true;${button}.textContent='${label}';`;
}

export function TextLink({ children, ...rest }: Attrs<"a">) {
  return (
    <a {...rest} class="cds--link">
      {children}
    </a>
  );
}

/** A link standing on its own rather than inside a sentence, so it takes a full
 *  touch target. */
export function ActionLink({ children, ...rest }: Attrs<"a">) {
  return (
    <a {...rest} class="cds--link ab-action">
      {children}
    </a>
  );
}

/** A quiet action that submits: the look of a link on a real button. */
export function ActionButton({ children, ...rest }: Attrs<"button">) {
  return (
    <button type="submit" {...rest} class="cds--link ab-action">
      {children}
    </button>
  );
}

function InvalidIcon({ class: className }: { class: string }) {
  return (
    <svg
      class={className}
      width="16"
      height="16"
      viewBox="0 0 16 16"
      fill="currentColor"
      aria-hidden="true"
    >
      <path d="M8,1C4.2,1,1,4.2,1,8s3.2,7,7,7s7-3.1,7-7S11.9,1,8,1z M7.5,4h1v5h-1C7.5,9,7.5,4,7.5,4z M8,12.2c-0.4,0-0.8-0.4-0.8-0.8s0.3-0.8,0.8-0.8c0.4,0,0.8,0.4,0.8,0.8S8.4,12.2,8,12.2z" />
    </svg>
  );
}

export function TextField({
  id,
  label,
  helper,
  aside,
  error,
  scriptedError = false,
  ...rest
}: {
  id: string;
  label: Child;
  helper?: Child;
  /** Sits opposite the label, for something said about the field. */
  aside?: Child;
  /** What is wrong with this one field. Takes the helper's place. */
  error?: string | null;
  /** Renders the empty error slot for a script to fill, with `data-invalid` on
   *  the wrapper, `aria-invalid` and `cds--text-input--invalid` on the input. */
  scriptedError?: boolean;
} & Omit<Attrs<"input">, "id">) {
  const describedBy = error ? `${id}-error` : helper ? `${id}-helper` : rest["aria-describedby"];
  return (
    <div class="cds--form-item ab-field">
      <div class="ab-field__label-row">
        <label class="cds--label" for={id}>
          {label}
        </label>
        {aside}
      </div>
      <div class="cds--text-input__field-wrapper" data-invalid={error ? "true" : undefined}>
        <input
          {...rest}
          id={id}
          aria-describedby={describedBy}
          aria-invalid={error ? "true" : undefined}
          class={`cds--text-input cds--text-input--lg cds--layout--size-lg${error ? " cds--text-input--invalid" : ""}`}
        />
        {(error || scriptedError) && (
          <InvalidIcon class="cds--text-input__invalid-icon" />
        )}
      </div>
      {(error || scriptedError) && (
        <div id={`${id}-error`} class="cds--form-requirement">
          {error}
        </div>
      )}
      {helper && !error && (
        <div id={`${id}-helper`} class="cds--form__helper-text">
          {helper}
        </div>
      )}
    </div>
  );
}

export function Select({
  id,
  label,
  options,
  helper,
  problem,
  ...rest
}: {
  id: string;
  label: string;
  options: { value: string; label: string; selected?: boolean }[];
  helper?: Child;
  /** What a script says when it refuses the choice. Shown in the helper's place
   *  while the control is `aria-invalid`; the script also points
   *  `aria-describedby` at `<id>-problem`. */
  problem?: string;
} & Omit<Attrs<"select">, "id">) {
  const refused = rest["aria-invalid"] && problem;
  return (
    <div class="cds--form-item ab-field">
      <div class="cds--select">
        <div class="ab-field__label-row">
          <label class="cds--label" for={id}>
            {label}
          </label>
        </div>
        <div class="cds--select-input__wrapper">
          <select
            {...rest}
            id={id}
            aria-describedby={refused ? `${id}-problem` : helper ? `${id}-helper` : undefined}
            class="cds--select-input cds--select-input--lg cds--layout--size-lg"
          >
            {options.map((option) => (
              <option value={option.value} selected={option.selected}>
                {option.label}
              </option>
            ))}
          </select>
          {problem && <InvalidIcon class="cds--select__invalid-icon" />}
          <svg
            class="cds--select__arrow"
            width="16"
            height="16"
            viewBox="0 0 16 16"
            fill="currentColor"
            aria-hidden="true"
          >
            <path d="M8 11 3 6 3.7 5.3 8 9.6 12.3 5.3 13 6z" />
          </svg>
        </div>
      </div>
      {helper && (
        <div id={`${id}-helper`} class="cds--form__helper-text">
          {helper}
        </div>
      )}
      {problem && (
        <div id={`${id}-problem`} class="ab-field__problem">
          {problem}
        </div>
      )}
    </div>
  );
}

/** A small count. The steppers are a script's to wire, by id; the arrow keys
 *  and typing work without one. */
export function NumberField({
  id,
  label,
  helper,
  decrement,
  increment,
  error,
  ...rest
}: {
  id: string;
  label: string;
  helper: Child;
  /** What is wrong with the count. Takes the helper's place. */
  error?: string | null;
  decrement: { id: string; label: string };
  increment: { id: string; label: string };
} & Omit<Attrs<"input">, "id" | "type">) {
  return (
    <div class="cds--form-item ab-field">
      <div class="cds--number cds--number--lg cds--layout--size-lg" data-invalid={error ? "true" : undefined}>
        <label class="cds--label" for={id}>
          {label}
        </label>
        <div class="cds--number__input-wrapper">
          <input
            {...rest}
            type="number"
            id={id}
            aria-describedby={error ? `${id}-error` : `${id}-helper`}
            aria-invalid={error ? "true" : undefined}
            data-invalid={error ? "true" : undefined}
          />
          {error && <InvalidIcon class="cds--number__invalid" />}
          <div class="cds--number__controls">
            <button
              type="button"
              id={decrement.id}
              class="cds--number__control-btn down-icon"
              aria-label={decrement.label}
            >
              <Icon name="subtract" />
            </button>
            <div class="cds--number__rule-divider" />
            <button
              type="button"
              id={increment.id}
              class="cds--number__control-btn up-icon"
              aria-label={increment.label}
            >
              <Icon name="add" />
            </button>
            <div class="cds--number__rule-divider" />
          </div>
        </div>
        {error && (
          <div id={`${id}-error`} class="cds--form-requirement">
            {error}
          </div>
        )}
      </div>
      <div id={`${id}-helper`} class="cds--form__helper-text">
        {helper}
      </div>
    </div>
  );
}

export function Checkbox({ id, label, ...rest }: { id: string; label: string } & Omit<Attrs<"input">, "id" | "type">) {
  return (
    <div class="cds--form-item cds--checkbox-wrapper ab-checkbox">
      <input {...rest} type="checkbox" id={id} class="cds--checkbox" />
      <label class="cds--checkbox-label" for={id}>
        <span class="cds--checkbox-label-text">{label}</span>
      </label>
    </div>
  );
}

const NOTIFICATION_ICONS = {
  error:
    "M10,1c-5,0-9,4-9,9s4,9,9,9s9-4,9-9S15,1,10,1z M13.5,14.5l-8-8l1-1l8,8L13.5,14.5z",
  success:
    "M10,1c-4.9,0-9,4.1-9,9s4.1,9,9,9s9-4,9-9S15,1,10,1z M8.7,13.5l-3.2-3.2l1-1l2.2,2.2l4.8-4.8l1,1L8.7,13.5z",
  info:
    "M10 1a9 9 0 1 0 0 18 9 9 0 0 0 0-18zM10 5a1 1 0 1 1 0 2 1 1 0 0 1 0-2zM12 14.5H8v-1.2h1.4V9.7H8.3V8.5h2.3v4.8H12z",
  warning:
    "M10,1c-5,0-9,4-9,9s4,9,9,9s9-4,9-9S15,1,10,1z M9.2,5h1.5v7H9.2V5z M10,16c-0.6,0-1-0.4-1-1s0.4-1,1-1s1,0.4,1,1S10.6,16,10,16z",
} as const;

/** Errors interrupt a screen reader; everything else waits its turn. */
export function InlineNotification({
  kind,
  action,
  standing = false,
  children,
  ...rest
}: {
  kind: keyof typeof NOTIFICATION_ICONS;
  /** Sits at the far end, for a dismiss button. */
  action?: Child;
  /** Part of the page rather than news, so it is not announced on its own. */
  standing?: boolean;
  children: Child;
} & Omit<Attrs<"div">, "role" | "children">) {
  return (
    <div
      {...rest}
      class={`cds--inline-notification cds--inline-notification--low-contrast cds--inline-notification--${kind} ab-notification`}
      role={standing ? undefined : kind === "error" ? "alert" : "status"}
    >
      <div class="cds--inline-notification__details">
        <svg
          class="cds--inline-notification__icon"
          width="20"
          height="20"
          viewBox="0 0 20 20"
          fill="currentColor"
          aria-hidden="true"
        >
          <path d={NOTIFICATION_ICONS[kind]} fill-rule="evenodd" />
        </svg>
        <div class="cds--inline-notification__text-wrapper">
          <div class="cds--inline-notification__subtitle">{children}</div>
        </div>
      </div>
      {action}
    </div>
  );
}

export function Tag({
  tone = "gray",
  children,
  ...rest
}: { tone?: "gray" | "blue" | "green" | "red" } & Attrs<"span">) {
  return (
    <span {...rest} class={`cds--tag cds--tag--${tone} cds--layout--size-md`}>
      {children}
    </span>
  );
}

/** A page that is one centred column: every sign-in, approval and recovery
 *  screen. Attributes land on the column, where the sign-in scripts look for
 *  their `data-ab-*` hooks. */
export function Column({
  title,
  lead,
  wide = false,
  children,
  ...rest
}: { title: string; lead?: Child; wide?: boolean; children?: Child } & Omit<Attrs<"section">, "title" | "children">) {
  return (
    <section {...rest} aria-labelledby="page-title" class={wide ? "ab-column ab-column--wide" : "ab-column"}>
      <h1 id="page-title" class="ab-column__title">
        {title}
      </h1>
      {lead && <p class="ab-column__lead">{lead}</p>}
      {children && <div class="ab-column__body">{children}</div>}
    </section>
  );
}

/** Small print under a form. */
export function Note({ children }: { children: Child }) {
  return <p class="ab-note">{children}</p>;
}

/** Label and value rows. */
export function Facts({ rows }: { rows: [label: string, value: Child][] }) {
  return (
    <dl class="ab-facts">
      {rows.map(([label, value]) => (
        <div>
          <dt>{label}</dt>
          <dd>{value}</dd>
        </div>
      ))}
    </dl>
  );
}

/** Title plus its one-line answer to "what is this page for". */
export function PageHead({ title, children }: { title: string; children?: Child }) {
  return (
    <div class="ab-page-head">
      <h1 class="ab-page-head__title">{title}</h1>
      {children && <p class="ab-page-head__lead">{children}</p>}
    </div>
  );
}

/** A titled part of a page, set straight on the background. */
export function Section({ title, lead, children }: { title: string; lead?: Child; children?: Child }) {
  return (
    <section class="ab-section">
      <h2 class="ab-section__title">{title}</h2>
      {lead && <p class="ab-section__lead">{lead}</p>}
      {children && <div class="ab-section__body">{children}</div>}
    </section>
  );
}

/** A raised surface, for figures and for words standing in for missing content.
 *  Never around a form: Carbon's fields are this same colour. */
export function Panel({ children }: { children?: Child }) {
  return <div class="ab-panel">{children}</div>;
}

/** Stands in for content that is empty. */
export function Notice({ text }: { text: string }) {
  return (
    <Panel>
      <p>{text}</p>
    </Panel>
  );
}

/** A row of figures inside a `Panel`; its children are `Metric`s. */
export function Metrics({ children }: { children?: Child }) {
  return <div class="ab-metrics">{children}</div>;
}

/** A panel that holds nothing but figures. */
export function MetricsPanel({ children }: { children?: Child }) {
  return (
    <Panel>
      <Metrics>{children}</Metrics>
    </Panel>
  );
}

/** `minor` is for a fact that sits beside the figures without being one. */
export function Metric({
  label,
  value,
  minor,
  note,
  children,
}: {
  label: string;
  value?: Child;
  minor?: boolean;
  /** Small print under the figure. */
  note?: Child;
  children?: Child;
}) {
  return (
    <div class={minor ? "ab-metric ab-metric--minor" : "ab-metric"}>
      <div class="ab-metric__label">{label}</div>
      {value !== undefined && <div class="ab-metric__value">{value}</div>}
      {note && <p class="ab-metric__note">{note}</p>}
      {children}
    </div>
  );
}

/** A sentence and the button it explains, closing off a `Panel`. */
export function PanelAction({ text, children }: { text: Child; children?: Child }) {
  return (
    <div class="ab-panel-action">
      <p>{text}</p>
      {children}
    </div>
  );
}

/** Buttons side by side, the main one first. */
export function ButtonRow({ children }: { children: Child }) {
  return <div class="ab-button-row">{children}</div>;
}

/**
 * On a phone each row stacks into a block, with every cell after the first
 * naming its own column. Restyling a table's `display` drops its semantics in
 * some browsers, which is why the roles it already has are spelled out.
 */
export function DataTable({
  label,
  columns,
  children,
}: {
  label: string;
  /** An empty string heads the column of row actions. */
  columns: string[];
  children: Child;
}) {
  return (
    <table class="ab-table ab-table--stack" role="table" aria-label={label}>
      <thead role="rowgroup">
        <tr role="row">
          {columns.map((column) => (
            <th role="columnheader" scope="col">
              {column || <span class="cds--visually-hidden">Actions</span>}
            </th>
          ))}
        </tr>
      </thead>
      <tbody role="rowgroup">
        {children}
      </tbody>
    </table>
  );
}

export function TableRow({ children }: { children: Child }) {
  return <tr role="row">{children}</tr>;
}

/** What the row is about. */
export function RowHead({ children }: { children: Child }) {
  return (
    <th role="rowheader" scope="row">
      {children}
    </th>
  );
}

export function Cell({ column, children }: { column: string; children: Child }) {
  return (
    <td role="cell" data-column={column}>
      {children}
    </td>
  );
}

export function RowActions({ children }: { children?: Child }) {
  return (
    <td role="cell" class="ab-table__actions">
      {children}
    </td>
  );
}

/**
 * Many columns of reference data, for the operator pages. Rows never stack: they are
 * compared down a column, so what does not fit scrolls sideways. Numbers are
 * set flush right, under a heading that follows them. The first cell of a row
 * is what the row is about.
 */
export function WideTable({
  label,
  columns,
  rows,
  empty,
}: {
  label: string;
  columns: string[];
  rows: Child[][];
  /** Said in place of the table when it has no rows. */
  empty: string;
}) {
  if (rows.length === 0) return <Notice text={empty} />;
  const numeric = columns.map((_, i) => rows.some((row) => typeof row[i] === "number"));
  const cell = (value: Child) => (typeof value === "number" ? formatCount(value) : value);
  const align = (i: number) => (numeric[i] ? "ab-table__number" : undefined);
  return (
    <div class="ab-table-scroll" role="region" aria-label={label} tabindex={0}>
      <table class="ab-table ab-table--wide" aria-label={label}>
        <thead>
          <tr>
            {columns.map((column, i) => (
              <th scope="col" class={align(i)}>
                {column}
              </th>
            ))}
          </tr>
        </thead>
        <tbody>
          {rows.map((row) => (
            <tr>
              {row.map((value, i) =>
                i === 0 ? <th scope="row">{cell(value)}</th> : <td class={align(i)}>{cell(value)}</td>
              )}
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

/** A phone cannot fit every tab, and opening on the first hides which page this
 *  is. Placed again once Plex is in, which is wider than the fallback. */
const SHOW_CURRENT_TAB = `(() => {
  const nav = document.currentScript.parentElement;
  const tab = nav.querySelector("[aria-current]");
  if (!tab) return;
  const show = () => {
    nav.scrollLeft = tab.offsetLeft - nav.offsetLeft - (nav.clientWidth - tab.offsetWidth) / 2;
  };
  show();
  document.fonts?.ready.then(show);
})();`;

/** Pages of one area, as Carbon's line tabs. Real links, so `nav` and
 *  `aria-current` rather than tab roles. */
export function TabNav({
  label,
  tabs,
}: {
  label: string;
  tabs: { href: string; label: string; current: boolean }[];
}) {
  return (
    <nav class="ab-tabs" aria-label={label}>
      {tabs.map((tab) => (
        <a href={tab.href} aria-current={tab.current ? "page" : undefined} class="ab-tabs__item">
          {tab.label}
        </a>
      ))}
      <script dangerouslySetInnerHTML={{ __html: SHOW_CURRENT_TAB }} />
    </nav>
  );
}

/** Reference text folded away under a line that says what it is. */
export function Disclosure({ summary, children }: { summary: string; children: Child }) {
  return (
    <details class="ab-disclosure">
      <summary>{summary}</summary>
      <div class="ab-disclosure__body">{children}</div>
    </details>
  );
}

/** Lines of one table cell or figure, one under the other. */
export function Stack({ children }: { children: Child }) {
  return <div class="ab-stack">{children}</div>;
}

export function Muted({ children }: { children: Child }) {
  return <span class="ab-muted">{children}</span>;
}

/** An identifier: code face, and allowed to break anywhere. */
export function Code({ children }: { children: Child }) {
  return <span class="ab-code">{children}</span>;
}

/**
 * A native `<dialog>`: `showModal()` brings the focus trap, Escape, the inert
 * page behind and focus back on the opener. Scripts open and close it through
 * `ui/dialog.ts`. `actions` are full-width halves, the safe one first. Put
 * `autofocus` on the one to start from: the safe one when the other destroys
 * something, so a stray Enter cannot.
 */
export function Modal({
  id,
  title,
  children,
  actions,
  closeHref,
  describedBy,
}: {
  id: string;
  title: string;
  children: Child;
  actions: Child;
  /** For a dialog that IS the page: it arrives open and works with no script,
   *  has room for two columns, and closing it goes here. */
  closeHref?: string;
  /** With `closeHref`: the id of what must be heard on arrival. A live region
   *  already in the page as it loads is not announced. */
  describedBy?: string;
}) {
  return (
    <dialog
      id={id}
      open={closeHref !== undefined}
      class={closeHref ? "ab-modal ab-modal--page" : "ab-modal"}
      aria-labelledby={`${id}-title`}
      aria-describedby={closeHref ? describedBy : `${id}-body`}
    >
      <h2 id={`${id}-title`} class="ab-modal__title">
        {title}
      </h2>
      <div id={`${id}-body`} class="ab-modal__body">
        {children}
      </div>
      <div class="ab-modal__footer">{actions}</div>
      {closeHref ? (
        <a href={closeHref} class="ab-modal__close" data-dialog-close aria-label="Close">
          <Icon name="close" />
        </a>
      ) : (
        <button type="button" class="ab-modal__close" data-dialog-close aria-label="Close">
          <Icon name="close" />
        </button>
      )}
    </dialog>
  );
}

const ICONS = {
  add: "M17 15V8h-2v7H8v2h7v7h2v-7h7v-2z",
  subtract: "M8 15h16v2H8z",
  menu: "M4 6h24v2H4zM4 24h24v2H4zM4 12h24v2H4zM4 18h24v2H4z",
  user: "M16 8a5 5 0 1 0 5 5 5 5 0 0 0-5-5zm0 8a3 3 0 1 1 3-3 3 3 0 0 1-3 3zM16 2a14 14 0 1 0 14 14A14.016 14.016 0 0 0 16 2zm-6 24.377V25a3 3 0 0 1 3-3h6a3 3 0 0 1 3 3v1.377a11.9 11.9 0 0 1-12 0zm13.993-1.451A5 5 0 0 0 19 20h-6a5 5 0 0 0-4.992 4.926 12 12 0 1 1 15.985 0z",
  chat: "M17.74 30 16 29l4-7h6a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2H6a2 2 0 0 0-2 2v12a2 2 0 0 0 2 2h9v2H6a4 4 0 0 1-4-4V8a4 4 0 0 1 4-4h20a4 4 0 0 1 4 4v12a4 4 0 0 1-4 4h-4.84zM8 10h16v2H8zM8 16h10v2H8z",
  close: "M17.414 16 24 9.414 22.586 8 16 14.586 9.414 8 8 9.414 14.586 16 8 22.586 9.414 24 16 17.414 22.586 24 24 22.586z",
} as const;

/** Carbon icon artwork (`@carbon/icons`, Apache-2.0). */
export function Icon({ name, class: className }: { name: keyof typeof ICONS; class?: string }) {
  return (
    <svg class={className} width="20" height="20" viewBox="0 0 32 32" fill="currentColor" aria-hidden="true">
      <path d={ICONS[name]} />
    </svg>
  );
}
