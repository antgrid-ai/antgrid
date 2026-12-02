import { expect, test } from "bun:test";
import { existsSync } from "node:fs";
import { join } from "node:path";
import { conptyPreloadHeld, spawnPty } from "../src/pty-native-lib";

const dir = join(import.meta.dir, "..", ".native", "conpty", "win32-x64");
const present = existsSync(join(dir, "conpty.dll")) && existsSync(join(dir, "OpenConsole.exe"));
const skipReason =
  process.platform !== "win32" ? "ConPTY is Windows-only"
  : process.arch !== "x64" ? "the redistributable ConPTY is x64-only"
  : !present ? "bridge/.native/conpty/win32-x64 lacks the files (run `npm run setup`)"
  : null;

if (skipReason) console.warn(`conpty-passthrough skipped: ${skipReason}`);

// The inbox console host gives a virama a cell of its own and re-renders the
// screen, so the cursor-positioned "Z" lands on the virama and it is lost.
test.skipIf(skipReason !== null)("the redistributable ConPTY passes a virama and cursor moves through unchanged", async () => {
  const wanted = "\x1b[2J\x1b[1;1Hக்\x1b[1;2HZ";
  const script = `process.stdout.write(${JSON.stringify(wanted)}); setTimeout(() => {}, 300)`;
  const pty = spawnPty(process.execPath, ["-e", script], { name: "xterm-256color", cols: 80, rows: 24, env: { ...process.env } as Record<string, string> });
  let out = "";
  pty.onData((d: string) => { out += d; });
  await new Promise<void>((resolve) => pty.onExit(() => resolve()));
  expect(out).toContain(wanted);
  expect(conptyPreloadHeld()).toBe(true);
}, 20_000);
