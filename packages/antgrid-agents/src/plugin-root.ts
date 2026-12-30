import { createHash } from "node:crypto";
import { existsSync, readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { atomicWriteFile } from "./atomic-file";
import * as memoryGuidance from "../assets/memory-guidance";
// Bun embeds text imports in compiled executables; TypeScript resolves the source module instead.
// @ts-expect-error Bun's text loader returns source text.
import opencode from "../assets/opencode/plugin.ts" with { type: "text" };
// @ts-expect-error Bun's text loader returns source text.
import kilo from "../assets/kilo/plugin.ts" with { type: "text" };
// @ts-expect-error Bun's text loader returns source text.
import antigravity from "../assets/antigravity/post-title.js" with { type: "text" };

// @ts-expect-error Bun embeds shell source as text.
import onStop from "../assets/hooks/on-stop" with { type: "text" };
// @ts-expect-error Bun embeds shell source as text.
import onNotification from "../assets/hooks/on-notification" with { type: "text" };
// @ts-expect-error Bun embeds shell source as text.
import resolvePort from "../assets/hooks/_resolve-api-port.sh" with { type: "text" };

const assets: Record<string, string> = {
  "hooks/on-stop": onStop,
  "hooks/on-notification": onNotification,
  "hooks/_resolve-api-port.sh": resolvePort,
  "opencode/plugin.ts": opencode as unknown as string,
  "opencode/package.json": '{"name":"@antgrid/opencode-plugin","type":"module","exports":{"./server":"./plugin.ts"}}\n',
  // Bun cannot bundle one file with both the text and TypeScript loaders.
  // Generated from every export, so the plugin's imports cannot outgrow it.
  "memory-guidance.ts": `// SPDX-License-Identifier: MPL-2.0\n${Object.entries(memoryGuidance)
    .map(([name, value]) => `export const ${name} = ${JSON.stringify(value)};\n`).join("")}`,
  "kilo/plugin.ts": kilo,
  "antigravity/post-title.js": antigravity,
  "package.json": '{"type":"module"}\n',
};
const digest = createHash("sha256").update(JSON.stringify(assets)).digest("hex");

/** Content-addressed files remain usable by external runtimes across bridge updates. */
export function materializeAgentAssets(directory: string): string {
  const root = join(directory, "agent-assets", digest);
  for (const [name, content] of Object.entries(assets)) {
    const path = join(root, name);
    if (!existsSync(path) || readFileSync(path, "utf8") !== content) {
      atomicWriteFile(path, content, { dirMode: 0o700, fileMode: 0o600 });
    }
  }
  return root;
}

/** Brings every installed copy of the hook scripts to this version's. The
 *  project installer puts a content-addressed path into the user's own settings
 *  files and nothing rewrites it, so an installed project would otherwise run
 *  the scripts it was installed with forever. This version's own folder counts
 *  too, since another build sharing the directory may have replaced its copy.
 *  Best-effort: a copy that cannot be replaced keeps working as it did. */
export function refreshInstalledHooks(directory: string): void {
  const base = join(directory, "agent-assets");
  let versions: string[];
  try { versions = readdirSync(base); } catch { return; }
  for (const version of versions) {
    if (!/^[0-9a-f]{64}$/.test(version) || !existsSync(join(base, version, "hooks"))) continue;
    for (const [name, content] of Object.entries(assets)) {
      if (!name.startsWith("hooks/")) continue;
      const path = join(base, version, name);
      try {
        // The scripts source each other, so a copy gets the whole set.
        if (!existsSync(path) || readFileSync(path, "utf8") !== content) atomicWriteFile(path, content, { dirMode: 0o700, fileMode: 0o600 });
      } catch { /* best-effort */ }
    }
  }
}

export function bundledPluginPath(directory: string, ...segments: string[]): string {
  const name = segments.join("/");
  if (!Object.hasOwn(assets, name)) throw new Error(`Unknown bundled agent asset: ${name}`);
  return join(materializeAgentAssets(directory), name);
}
