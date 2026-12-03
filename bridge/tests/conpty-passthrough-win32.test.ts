import { expect, test } from "bun:test";
import { conptyChoice, conptyPreloadHeld, spawnPty } from "../src/pty-native-lib";

const choice = conptyChoice();
if (choice.kind !== "dir") console.warn(`conpty-passthrough skipped: ${choice.reason} (on Windows x64, run \`npm run setup\`)`);

// The inbox console host gives a virama a cell of its own and re-renders the
// screen, so the cursor-positioned "Z" lands on the virama and it is lost.
test.skipIf(choice.kind !== "dir")("the redistributable ConPTY passes a virama and cursor moves through unchanged", async () => {
  const wanted = "\x1b[2J\x1b[1;1Hக்\x1b[1;2HZ";
  const script = `process.stdout.write(${JSON.stringify(wanted)}); setTimeout(() => {}, 300)`;
  const pty = spawnPty(process.execPath, ["-e", script], { name: "xterm-256color", cols: 80, rows: 24, env: { ...process.env } as Record<string, string> });
  let out = "";
  pty.onData((d: string) => { out += d; });
  await new Promise<void>((resolve) => pty.onExit(() => resolve()));
  expect(out).toContain(wanted);
  expect(conptyPreloadHeld()).toBe(true);
}, 20_000);
