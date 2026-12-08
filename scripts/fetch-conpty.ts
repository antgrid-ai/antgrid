/**
 * Fetches Microsoft's ConPTY (conpty.dll + OpenConsole.exe) from the pinned
 * NuGet package. Why the bridge needs it: `bridge/src/pty-native-lib.ts`.
 *
 *   bun run scripts/fetch-conpty.ts               # the development copy the bridge reads from source
 *   bun run scripts/fetch-conpty.ts --out <dir>   # packaging: beside antgrid-bridge.exe
 *
 * Every byte is checked against conpty-pin.json before anything is written.
 */
import { createHash } from "node:crypto";
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { createRequire } from "node:module";
import { dirname, resolve } from "node:path";
import { parseArgs } from "node:util";
import { inflateRawSync } from "node:zlib";
import { atomicWriteFile } from "../packages/antgrid-agents/src/atomic-file";

// The root workspace declares no zod; borrow the bridge's, as check-iroh-packaging.ts does.
const { z } = createRequire(new URL("../bridge/package.json", import.meta.url))("zod") as typeof import("zod");

const ROOT = resolve(import.meta.dirname, "..");
const PIN_PATH = resolve(import.meta.dirname, "conpty/conpty-pin.json");
const CACHE_DIR = resolve(ROOT, ".tmp/conpty-cache");
/** Where a bridge run from source looks (`resolveConptyDir`'s dev-checkout origin). */
export const DEV_CONPTY_DIR = resolve(ROOT, "bridge/.native/conpty/win32-x64");

const SHA256 = z.string().regex(/^[0-9a-f]{64}$/);
const FileSchema = z.object({ entry: z.string().min(1), sha256: SHA256 });
export const PinSchema = z.object({
  package: z.string().min(1),
  version: z.string().min(1),
  url: z.url(),
  sha256: SHA256,
  files: z.object({ "conpty.dll": FileSchema, "OpenConsole.exe": FileSchema }),
});
export type ConptyPin = z.infer<typeof PinSchema>;

export function loadPin(): ConptyPin {
  return PinSchema.parse(JSON.parse(readFileSync(PIN_PATH, "utf8")));
}

export function sha256Hex(data: Uint8Array): string {
  return createHash("sha256").update(data).digest("hex");
}

/** Reads one entry out of a zip held in memory. Supports stored and deflate. */
export function readZipEntry(zip: Uint8Array, name: string): Buffer {
  const buf = Buffer.from(zip.buffer, zip.byteOffset, zip.byteLength);
  // The end-of-central-directory record may be followed by a comment of up to 64 KiB.
  let eocd = -1;
  for (let i = buf.length - 22; i >= Math.max(0, buf.length - 22 - 0xffff); i--) {
    if (buf.readUInt32LE(i) === 0x06054b50) {
      eocd = i;
      break;
    }
  }
  if (eocd < 0) throw new Error("not a zip archive: end of central directory not found");
  const count = buf.readUInt16LE(eocd + 10);
  let p = buf.readUInt32LE(eocd + 16);
  for (let n = 0; n < count; n++) {
    if (buf.readUInt32LE(p) !== 0x02014b50) throw new Error("corrupt zip central directory");
    const method = buf.readUInt16LE(p + 10);
    const compSize = buf.readUInt32LE(p + 20);
    const size = buf.readUInt32LE(p + 24);
    const nameLen = buf.readUInt16LE(p + 28);
    const extraLen = buf.readUInt16LE(p + 30);
    const commentLen = buf.readUInt16LE(p + 32);
    const localOffset = buf.readUInt32LE(p + 42);
    const entryName = buf.toString("utf8", p + 46, p + 46 + nameLen);
    p += 46 + nameLen + extraLen + commentLen;
    if (entryName !== name) continue;

    if (buf.readUInt32LE(localOffset) !== 0x04034b50) {
      throw new Error(`corrupt zip local header for ${name}`);
    }
    const dataStart =
      localOffset + 30 + buf.readUInt16LE(localOffset + 26) + buf.readUInt16LE(localOffset + 28);
    const raw = buf.subarray(dataStart, dataStart + compSize);
    let out: Buffer;
    if (method === 0) out = Buffer.from(raw);
    else if (method === 8) out = inflateRawSync(raw);
    else throw new Error(`unsupported zip compression method ${method} for ${name}`);
    if (out.length !== size) throw new Error(`size mismatch extracting ${name}`);
    return out;
  }
  throw new Error(`entry not found in package: ${name}`);
}

function fileHashIs(path: string, sha256: string): boolean {
  return existsSync(path) && sha256Hex(readFileSync(path)) === sha256;
}

export interface FetchOptions {
  pin: ConptyPin;
  outDir: string;
  cacheDir?: string;
  download?: (url: string) => Promise<Uint8Array>;
  log?: (line: string) => void;
}

async function defaultDownload(url: string): Promise<Uint8Array> {
  const res = await fetch(url);
  if (!res.ok) throw new Error(`download failed: ${res.status} ${res.statusText} for ${url}`);
  return new Uint8Array(await res.arrayBuffer());
}

export async function fetchConpty(opts: FetchOptions): Promise<"up-to-date" | "fetched"> {
  const { pin, outDir } = opts;
  const log = opts.log ?? (() => {});
  const names = ["conpty.dll", "OpenConsole.exe"] as const;

  if (names.every((n) => fileHashIs(resolve(outDir, n), pin.files[n].sha256))) {
    log(`ConPTY ${pin.version} already up to date in ${outDir}`);
    return "up-to-date";
  }

  const cachePath = opts.cacheDir ? resolve(opts.cacheDir, `${pin.version}.nupkg`) : undefined;
  let nupkg: Uint8Array | undefined;
  if (cachePath && existsSync(cachePath)) {
    const cached = readFileSync(cachePath);
    if (sha256Hex(cached) === pin.sha256) {
      nupkg = cached;
      log(`using cached ${cachePath}`);
    }
  }
  if (!nupkg) {
    log(`downloading ${pin.url}`);
    nupkg = await (opts.download ?? defaultDownload)(pin.url);
    const actual = sha256Hex(nupkg);
    if (actual !== pin.sha256) {
      throw new Error(`nupkg sha256 mismatch: expected ${pin.sha256}, got ${actual}`);
    }
    if (cachePath) {
      mkdirSync(dirname(cachePath), { recursive: true });
      writeFileSync(cachePath, nupkg);
    }
  }

  // Verify everything before writing anything so a bad package never leaves a half-populated dir.
  const pkg = nupkg;
  const extracted = names.map((n) => {
    const data = readZipEntry(pkg, pin.files[n].entry);
    const actual = sha256Hex(data);
    if (actual !== pin.files[n].sha256) {
      throw new Error(`${n} sha256 mismatch: expected ${pin.files[n].sha256}, got ${actual}`);
    }
    return [n, data] as const;
  });

  for (const [n, data] of extracted) {
    const dest = resolve(outDir, n);
    try {
      atomicWriteFile(dest, data);
    } catch (err) {
      // A running bridge holds conpty.dll loaded and its terminals hold OpenConsole.exe open.
      throw new Error(`cannot replace ${dest} (${err instanceof Error ? err.message : String(err)}); stop running Antgrid bridges and retry`);
    }
  }
  log(`ConPTY ${pin.version} written to ${outDir}`);
  return "fetched";
}

/** The committed pin and the checkout's download cache, for every real caller. */
export function stageConpty(outDir: string, log: (line: string) => void = (l) => console.log(l)) {
  return fetchConpty({ pin: loadPin(), outDir, cacheDir: CACHE_DIR, log });
}

if (import.meta.main) {
  const fail = (err: unknown) => `fetch-conpty: ${err instanceof Error ? err.message : String(err)}`;
  let out: string | undefined;
  try {
    ({ out } = parseArgs({ options: { out: { type: "string" } } }).values);
  } catch (err) {
    console.error(`${fail(err)}\nusage: fetch-conpty.ts [--out <dir>]`);
    process.exit(1);
  }
  if (out !== undefined) {
    // Packaging: a build without these files ships a bridge that corrupts Indic text.
    try {
      await stageConpty(resolve(out));
    } catch (err) {
      console.error(fail(err));
      process.exit(1);
    }
  } else if (process.platform === "win32") {
    // Development: optional, since the bridge falls back to the built-in host with a warning.
    try {
      await stageConpty(DEV_CONPTY_DIR);
    } catch (err) {
      console.warn(`${fail(err)}; terminals will use the built-in console host until this is rerun`);
    }
  }
}
