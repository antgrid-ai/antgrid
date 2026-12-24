// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

/**
 * Wires the `<dialog>` that `Modal` renders: its close button and anything
 * matching `dismiss` close it, and Escape is the browser's. The backdrop does not: each
 * of these asks for a decision. Whatever the way out, `close` fires once.
 */
export function bindDialog(id: string, dismiss: string): HTMLDialogElement | null {
  const dialog = document.getElementById(id) as HTMLDialogElement | null;
  dialog?.addEventListener("click", (ev) => {
    const el = ev.target as HTMLElement;
    if (el.closest(`${dismiss}, [data-dialog-close]`)) dialog.close();
  });
  return dialog;
}
