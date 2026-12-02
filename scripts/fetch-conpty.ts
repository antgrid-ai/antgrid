/**
 * Fetches Microsoft's ConPTY (conpty.dll + OpenConsole.exe) from the pinned
 * NuGet package.
 *
 *   bun run scripts/fetch-conpty.ts --out <dir> [--arch win32-x64]
 *
 * Why: the console host built into Windows keeps its own copy of the screen,
 * gives some combining marks (e.g. the Tamil virama) a cell of their own, and
 * re-emits that copy, so cursor-positioned programs lose characters. The
 * redistributable ConPTY passes the program's bytes through. Pure download +
 * extract so CI on any OS can stage the files. Every byte is checked against
 * conpty-pin.json.
 */
import { createHash } from "node:crypto";
import { existsSync, mkdirSync, readFileSync, renameSync, writeFileSync } from "node:fs";
import { createRequire } from "node:module";
import { dirname, resolve } from "node:path";
import { inflateRawSync } from "node:zlib";

// The root workspace declares no zod; borrow the bridge's, as check-iroh-packaging.ts does.
const { z } = createRequire(new URL("../bridge/package.json", import.meta.url))("zod") as typeof import("zod");

const ROOT = resolve(import.meta.dirname, "..");
const PIN_PATH = resolve(import.meta.dirname, "conpty/conpty-pin.json");
const SHA256 = z.string().regex(/^[0-9a-f]{64}$/);

const FileSchema = z.object({ entry: z.string().min(1), sha256: SHA256 });
export const PinSchema = z.object({
  package: z.string().min(1),
  version: z.string().min(1),
  url: z.url(),
  sha256: SHA256,
  arches: z.record(
    z.string().min(1),
    z.object({ "conpty.dll": FileSchema, "OpenConsole.exe": FileSchema }),
  ),
});
export type ConptyPin = z.infer<typeof PinSchema>;

export function loadPin(path = PIN_PATH): ConptyPin {
  return PinSchema.parse(JSON.parse(readFileSync(path, "utf8")));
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
  arch: string;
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

/** Returns "up-to-date" when nothing needed writing, else "fetched". */
export async function fetchConpty(opts: FetchOptions): Promise<"up-to-date" | "fetched"> {
  const { pin, arch, outDir } = opts;
  const log = opts.log ?? (() => {});
  const files = Object.hasOwn(pin.arches, arch) ? pin.arches[arch] : undefined;
  if (!files) {
    throw new Error(`no ConPTY pin for arch "${arch}" (known: ${Object.keys(pin.arches).join(", ")})`);
  }
  const names = ["conpty.dll", "OpenConsole.exe"] as const;

  if (names.every((n) => fileHashIs(resolve(outDir, n), files[n].sha256))) {
    log(`ConPTY ${pin.version} (${arch}) already up to date in ${outDir}`);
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
    const data = readZipEntry(pkg, files[n].entry);
    const actual = sha256Hex(data);
    if (actual !== files[n].sha256) {
      throw new Error(`${n} sha256 mismatch: expected ${files[n].sha256}, got ${actual}`);
    }
    return [n, data] as const;
  });

  mkdirSync(outDir, { recursive: true });
  for (const [n, data] of extracted) {
    const dest = resolve(outDir, n);
    const tmp = `${dest}.${process.pid}.part`;
    writeFileSync(tmp, data);
    try {
      renameSync(tmp, dest);
    } catch (err) {
      // A running bridge holds conpty.dll loaded and its terminals hold OpenConsole.exe open.
      throw new Error(`cannot replace ${dest} (${err instanceof Error ? err.message : String(err)}); stop running Antgrid bridges and retry`);
    }
  }
  log(`ConPTY ${pin.version} (${arch}) written to ${outDir}`);
  return "fetched";
}

function parseArgs(argv: string[]): { out: string; arch: string } {
  let out: string | undefined;
  let arch = "win32-x64";
  const usage = "usage: fetch-conpty.ts --out <dir> [--arch win32-x64]";
  const value = (i: number) => {
    const v = argv[i];
    if (v === undefined || v.startsWith("--")) throw new Error(usage);
    return v;
  };
  for (let i = 0; i < argv.length; i++) {
    if (argv[i] === "--out") out = value(++i);
    else if (argv[i] === "--arch") arch = value(++i);
    else throw new Error(`unknown argument: ${argv[i]}`);
  }
  if (!out) throw new Error(usage);
  return { out: resolve(out), arch };
}

if (import.meta.main) {
  try {
    const { out, arch } = parseArgs(process.argv.slice(2));
    await fetchConpty({
      pin: loadPin(),
      arch,
      outDir: out,
      cacheDir: resolve(ROOT, ".tmp/conpty-cache"),
      log: (l) => console.log(l),
    });
  } catch (err) {
    console.error(`fetch-conpty: ${err instanceof Error ? err.message : String(err)}`);
    process.exit(1);
  }
}
