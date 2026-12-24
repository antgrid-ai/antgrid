// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

/**
 * Revoke confirmation for the devices page.
 *
 * Replaces `hx-confirm`, which htmx implements with the browser's native
 * `window.confirm`. The row button carries no `hx-*` attributes at all — this
 * script issues the DELETE itself once the user confirms, then drops the row.
 *
 * Deliberately does NOT go through htmx: Vite bundles `htmx.org/dist/htmx.min.js`
 * as an ES module, so htmx initializes and processes `hx-*` attributes but never
 * assigns `window.htmx`. Reaching for that global made the Revoke button a
 * silent no-op. The endpoint returns an empty body, so the swap htmx would have
 * performed is just `row.remove()` — not worth a dependency on how the vendor
 * bundle happens to expose itself.
 */

import { bindDialog } from "../dialog.js";

type PendingRevoke = { url: string; target: string; name: string };

let pending: PendingRevoke | null = null;
let inFlight = false;
let dialog: HTMLDialogElement | null = null;

/** By device, not by object: closing and reopening the same row's dialog while
 *  the request runs must still show its answer. */
function stillOpenOn(target: PendingRevoke): boolean {
  return pending?.url === target.url;
}

function byId(id: string): HTMLElement | null {
  return document.getElementById(id);
}

function setError(message: string) {
  const box = byId("revoke-device-error-box");
  const el = byId("revoke-device-error");
  if (!box || !el) return;
  box.hidden = message === "";
  el.textContent = message;
}

function open(button: HTMLElement) {
  const url = button.dataset.revokeUrl;
  const target = button.dataset.revokeTarget;
  if (!url || !target || !dialog) return;

  const label = button.dataset.revokeName || "This device";
  pending = { url, target, name: label };
  setError("");
  const name = byId("revoke-device-name");
  // textContent, never innerHTML — displayName is user-supplied.
  if (name) name.textContent = label;
  // Distinguishes rows that share a display name; see RevokeDeviceModal.
  const meta = byId("revoke-device-meta");
  if (meta) meta.textContent = button.dataset.revokeMeta ?? "";
  dialog.showModal();
}

function setBusy(busy: boolean) {
  inFlight = busy;
  const confirm = byId("revoke-device-confirm") as HTMLButtonElement | null;
  if (!confirm) return;
  confirm.disabled = busy;
  confirm.textContent = busy ? "Revoking…" : "Revoke";
}

/** The row took the button that opened the dialog with it, so focus goes to the
 *  next one, and the page says what happened. */
function announceRevoked(name: string, next: HTMLElement | null) {
  const box = byId("revoke-device-done-box");
  const el = byId("revoke-device-done");
  if (box && el) {
    box.hidden = false;
    el.textContent = `${name} was revoked.`;
  }
  next?.focus();
}

async function confirmRevoke() {
  const target = pending;
  // The row is removed on success, so a double-click must not fire a second
  // DELETE against an id that is already gone.
  if (!target || inFlight) return;
  setBusy(true);
  setError("");

  try {
    const res = await fetch(target.url, {
      method: "DELETE",
      credentials: "same-origin",
      headers: { "x-requested-with": "fetch" },
    });
    if (!res.ok) {
      // Never fail silently — a revoke that did nothing must say so, or the
      // device looks cut off while it is still live on the account.
      // The reader may have moved on to another row's dialog, where this
      // failure would read as that device's.
      if (stillOpenOn(target)) {
        setError(
          res.status === 404
            ? "That device is already revoked. Reload the page."
            : `Could not revoke (HTTP ${res.status}). Try again.`,
        );
      }
      return;
    }
    const row = document.querySelector(target.target);
    const beside = row?.nextElementSibling ?? row?.previousElementSibling;
    row?.remove();
    if (!document.querySelector("[data-revoke-url]")) {
      // The server draws what an account with no devices sees.
      location.reload();
      return;
    }
    const wasOpen = stillOpenOn(target);
    if (wasOpen) dialog?.close();
    announceRevoked(
      target.name,
      wasOpen ? (beside?.querySelector<HTMLElement>("[data-revoke-url]") ?? null) : null,
    );
  } catch {
    if (stillOpenOn(target)) {
      setError("Could not reach the server. Check your connection and try again.");
    }
  } finally {
    setBusy(false);
  }
}

function init() {
  dialog = bindDialog("revoke-device-modal", "[data-revoke-dismiss]");
  // Escape, the close button and Cancel all end here, so none can leave a target
  // behind.
  dialog?.addEventListener("close", () => {
    // The event is queued, so the dialog may already be open again.
    if (dialog?.open) return;
    pending = null;
    setError("");
  });

  // Delegated: rows disappear as they are revoked, and the table is re-rendered
  // server-side on navigation — nothing here should hold a per-row listener.
  document.addEventListener("click", (ev) => {
    const el = ev.target as HTMLElement | null;
    const trigger = el?.closest<HTMLElement>("[data-revoke-url]");
    if (trigger) {
      ev.preventDefault();
      open(trigger);
      return;
    }
    if (el?.closest("#revoke-device-confirm")) {
      ev.preventDefault();
      void confirmRevoke();
    }
  });
}

init();
