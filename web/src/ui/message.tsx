// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import type { Child } from "hono/jsx";
import { ActionLink, Column } from "./carbon.js";
import { Layout, type LayoutUser } from "./layout.js";

/** A refused request a browser lands on: what happened, what to do, one way on.
 *  Analytics stays off because several of these URLs carry a token. */
export function MessagePage(props: {
  title: string;
  children: Child;
  action?: { href: string; label: string };
  user?: LayoutUser | null;
}) {
  return (
    <Layout title={props.title} user={props.user} analytics={false}>
      <Column title={props.title} lead={props.children}>
        {props.action && <ActionLink href={props.action.href}>{props.action.label}</ActionLink>}
      </Column>
    </Layout>
  );
}
