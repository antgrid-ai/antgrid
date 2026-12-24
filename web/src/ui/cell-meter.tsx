// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import { Metric } from "./carbon.js";

/**
 * Capacity drawn as discrete cells — the product's namesake made literal, and
 * the one thing this console can show that the marketing site can only
 * illustrate: the grid field behind its hero, with the reader's real numbers
 * in it.
 *
 * It is also a better read than the fraction it replaces. "2 / 5" has to be
 * subtracted before it means anything; three empty cells IS the headroom, at a
 * glance and without arithmetic.
 *
 * Past `MAX_CELLS` the cells stop being countable and become texture, so the
 * meter degrades to a proportional bar. Enterprise's worker limit is 100. The
 * ceiling is on the CELLS DRAWN, not on the limit: a downgrade leaves `used`
 * far above a small `limit`, and gating on the limit alone drew one red
 * square per machine over it.
 */

const MAX_CELLS = 12;

export type CellMeterProps = {
  label: string;
  used: number;
  /** Null when there is no cap to measure against, which draws no meter. */
  limit: number | null;
  /** Plural noun for the screen-reader label — "machines", "seats". */
  unit: string;
};

function Usage({ used, limit, over = false }: { used: number; limit: number | string; over?: boolean }) {
  return (
    <span>
      <span class={over ? "ab-metric__over" : undefined}>{used}</span>
      <span class="ab-metric__limit"> / {limit}</span>
    </span>
  );
}

export function CellMeter({ label, used, limit, unit }: CellMeterProps) {
  if (limit === null) return <Metric label={label} value={<Usage used={used} limit="—" />} />;

  // A plan downgrade can leave an account above its own cap, so `used > limit`
  // is a real state and not a bug to clamp away. It reads as red overflow
  // cells rather than a silently truncated row.
  const over = Math.max(0, used - limit);
  const filled = Math.min(used, limit);

  return (
    <Metric
      label={label}
      value={<Usage used={used} limit={limit} over={over > 0} />}
    >
      <div
        role="img"
        aria-label={
          over > 0
            ? `${used} of ${limit} ${unit} in use — ${over} over the limit`
            : `${used} of ${limit} ${unit} in use`
        }
      >
        {limit > 0 && limit <= MAX_CELLS && used <= MAX_CELLS ? (
          <div class="ab-meter" aria-hidden="true">
            {Array.from({ length: filled }, () => (
              <span class="ab-meter__cell ab-meter__cell--used" />
            ))}
            {Array.from({ length: over }, () => (
              <span class="ab-meter__cell ab-meter__cell--over" />
            ))}
            {Array.from({ length: Math.max(0, limit - filled) }, () => (
              <span class="ab-meter__cell" />
            ))}
          </div>
        ) : (
          <div class="ab-meter ab-meter--bar" aria-hidden="true">
            <div
              class={over > 0 ? "ab-meter__fill ab-meter__fill--over" : "ab-meter__fill"}
              style={`width:${limit > 0 ? Math.min(100, Math.round((used / limit) * 100)) : 0}%`}
            />
          </div>
        )}
      </div>
    </Metric>
  );
}
