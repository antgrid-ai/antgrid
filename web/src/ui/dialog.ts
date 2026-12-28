// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

/**
 * Wires the `<dialog>` that `Modal` renders: anything marked `data-dialog-close`
 * closes it, and Escape is the browser's. The backdrop does not: each of these
 * asks for a decision. Whatever the way out, `close` fires once.
 */
export function bindDialog(id: string): HTMLDialogElement | null {
  const dialog = document.getElementById(id) as HTMLDialogElement | null;
  dialog?.addEventListener("click", (ev) => {
    if ((ev.target as HTMLElement).closest("[data-dialog-close]")) dialog.close();
  });
  return dialog;
}
