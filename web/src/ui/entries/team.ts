// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

/**
 * Asks before a member is removed or the reader leaves.
 *
 * Each action stays an ordinary form that names its dialog in `data-confirm`, so
 * it still works when this script does not load; all this adds is the question.
 */

import { bindDialog } from "../dialog.js";

const DIALOGS = ["leave-team-modal", "remove-member-modal"];

let asking: HTMLFormElement | null = null;

for (const id of DIALOGS) {
  const dialog = bindDialog(id);
  dialog?.querySelector("[data-confirm-accept]")?.addEventListener("click", (ev) => {
    if (!asking) return;
    // The reply is a new page, so nothing re-enables this.
    const accept = ev.currentTarget as HTMLButtonElement;
    accept.disabled = true;
    accept.textContent = accept.dataset.busy ?? accept.textContent;
    // Not requestSubmit(): that would raise the event below and ask again.
    asking.submit();
  });
}

document.addEventListener("submit", (ev) => {
  const form = ev.target as HTMLFormElement;
  const id = form.dataset.confirm;
  const dialog = id ? (document.getElementById(id) as HTMLDialogElement | null) : null;
  if (!dialog) return;
  ev.preventDefault();
  asking = form;
  const name = dialog.querySelector("[data-confirm-name]");
  // textContent, never innerHTML: the address is user-supplied.
  if (name) name.textContent = form.dataset.confirmName ?? "";
  dialog.showModal();
});

// Back from the reply can restore this page as it was left, button disabled.
window.addEventListener("pageshow", (ev) => {
  if (ev.persisted) location.reload();
});
