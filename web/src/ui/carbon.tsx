// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import type { Child, JSX } from "hono/jsx";

// Carbon's markup for the parts these pages use, so a page names a component
// and never a `cds--` class. The rules behind them are in carbon.scss.

type ButtonLook = {
  /** Carbon allows one `primary` per page. */
  kind?: "primary" | "secondary" | "tertiary" | "ghost" | "danger";
  full?: boolean;
  /** For the action that carries the reader to the next step. */
  arrow?: boolean;
};

function buttonClass({ kind = "primary", full, arrow }: ButtonLook): string {
  return [
    "cds--btn cds--btn--lg",
    `cds--btn--${kind}`,
    full && "ab-btn--full",
    arrow && "ab-btn--arrow",
  ]
    .filter(Boolean)
    .join(" ");
}

type Attrs<Tag extends keyof JSX.IntrinsicElements> = Omit<JSX.IntrinsicElements[Tag], "class">;

/** `children` is the label alone: the sign-in scripts read and replace it
 *  through `textContent`. */
export function Button({ kind, full, arrow, children, ...rest }: ButtonLook & Attrs<"button">) {
  return (
    <button type="submit" {...rest} class={buttonClass({ kind, full, arrow })}>
      {children}
    </button>
  );
}

export function ButtonLink({ kind, full, arrow, children, ...rest }: ButtonLook & Attrs<"a">) {
  return (
    <a {...rest} class={buttonClass({ kind, full, arrow })}>
      {children}
    </a>
  );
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

export function TextField({
  id,
  label,
  helper,
  aside,
  ...rest
}: {
  id: string;
  label: string;
  helper?: Child;
  /** Sits opposite the label, for something said about the field. */
  aside?: Child;
} & Omit<Attrs<"input">, "id">) {
  return (
    <div class="cds--form-item ab-field">
      <div class="ab-field__label-row">
        <label class="cds--label" for={id}>
          {label}
        </label>
        {aside}
      </div>
      <input
        {...rest}
        id={id}
        aria-describedby={helper ? `${id}-helper` : undefined}
        class="cds--text-input cds--text-input--lg cds--layout--size-lg"
      />
      {helper && (
        <div id={`${id}-helper`} class="cds--form__helper-text">
          {helper}
        </div>
      )}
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
  children,
}: {
  kind: keyof typeof NOTIFICATION_ICONS;
  children: Child;
}) {
  return (
    <div
      class={`cds--inline-notification cds--inline-notification--low-contrast cds--inline-notification--${kind} ab-notification`}
      role={kind === "error" ? "alert" : "status"}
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
    </div>
  );
}

export function Tag({ children, ...rest }: Attrs<"span">) {
  return (
    <span {...rest} class="cds--tag cds--tag--gray cds--layout--size-md">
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

const ICONS = {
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
