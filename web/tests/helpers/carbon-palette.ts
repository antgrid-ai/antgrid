// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import { realpathSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { compileString } from "sass";
import type { Theme } from "../../src/ui/theme.js";

export type Scheme = Theme;
export const HEX = "#[0-9a-fA-F]{6}";

/** Carbon's two themes, compiled the way _carbon-components.scss emits them. */
const styles = resolve(import.meta.dir, "../../node_modules/@carbon/styles");
const carbonCss = compileString(
  `@use '@carbon/styles/scss/theme'; @use '@carbon/styles/scss/themes';
   @use '@carbon/styles/scss/components/button/tokens' as button;
   @include theme.add-component-tokens(button.$button-tokens);
   light { @include theme.theme(themes.$white); } dark { @include theme.theme(themes.$g100); }`,
  { loadPaths: [resolve(styles, "../.."), dirname(dirname(realpathSync(styles)))] },
).css;

/** One of Carbon's colour tokens, as a hex. */
export function carbon(scheme: Scheme, name: string): string {
  const block = carbonCss.slice(carbonCss.indexOf(`${scheme} {`));
  const m = block.slice(0, block.indexOf("}")).match(new RegExp(`--cds-${name}:\\s*(${HEX})\\s*;`));
  if (!m) throw new Error(`carbon: --cds-${name} is missing, or not a hex`);
  return m[1];
}
