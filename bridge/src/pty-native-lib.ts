import { existsSync, readFileSync } from "node:fs";
import { dirname, extname, join } from "node:path";
import { resolveAbDir } from "./antgrid-dir";
import { atomicWriteFile } from "./discovery";
import { logger } from "./logger";

const log = logger.child({ component: "pty-native-lib" });

// bun-pty `dlopen`s its native library at import time. In a `--compile` binary
// that library is an embedded `$bunfs` path, and Bun can only load it by
// extracting a copy to the OS temp dir under a fresh random name
// (`.<16 hex>-<n>.dll`) that it never deletes or reuses. So bun-pty is loaded
// only here, on the first PTY spawn, and in a compiled build it is pointed at
// one content-addressed copy through `BUN_PTY_LIB`, which it honours before its
// embedded one.

type BunPty = typeof import("bun-pty");
type PtySpawnOptions = import("bun-pty").IPtyForkOptions;

const PTY_LIB_ENV = "BUN_PTY_LIB";

const compiled = process.env.ANTGRID_BRIDGE_COMPILED === "1";

let bunPty: BunPty | undefined;

// The console host the OS ships re-renders the screen and gives a Tamil virama
// a cell of its own, which corrupts cursor-positioned TUIs. Microsoft's
// redistributable ConPTY (conpty.dll + OpenConsole.exe) passes bytes through.
// portable-pty (inside bun-pty's rust_pty.dll) LoadLibrary's "conpty.dll" by
// bare name and otherwise falls back to kernel32's built-in one, so loading
// ours by absolute path first makes that bare-name lookup hit our module.
const CONPTY_DLL = "conpty.dll";
const CONPTY_HOST = "OpenConsole.exe";
const CONPTY_ARCH_DIR = "win32-x64";
const CONPTY_ENV = "ANTGRID_CONPTY";

export interface ConptyDirInputs {
  platform: NodeJS.Platform;
  arch: string;
  /** Directory of the running executable (`dirname(process.execPath)`). */
  execDir: string;
  compiled: boolean;
  /** Directory of this module, used only for non-compiled runs. */
  moduleDir: string;
  exists: (path: string) => boolean;
  env: Record<string, string | undefined>;
}

export type ConptyDirChoice =
  | { kind: "dir"; dir: string; origin: "beside-executable" | "dev-checkout" }
  | { kind: "builtin"; reason: "not-windows" | "unsupported-arch" | "env-override" | "not-found" };

/**
 * Where the redistributable ConPTY lives, if anywhere. Both files must be
 * present: conpty.dll looks for OpenConsole.exe in its own directory and, when
 * it is missing, silently falls back to the inbox console host.
 */
export function resolveConptyDir(i: ConptyDirInputs): ConptyDirChoice {
  if (i.platform !== "win32") return { kind: "builtin", reason: "not-windows" };
  if (i.arch !== "x64") return { kind: "builtin", reason: "unsupported-arch" };
  if (i.env[CONPTY_ENV] === "builtin") return { kind: "builtin", reason: "env-override" };
  const holdsBoth = (dir: string) => i.exists(join(dir, CONPTY_DLL)) && i.exists(join(dir, CONPTY_HOST));
  if (holdsBoth(i.execDir)) return { kind: "dir", dir: i.execDir, origin: "beside-executable" };
  if (!i.compiled) {
    const dev = join(i.moduleDir, "..", ".native", "conpty", CONPTY_ARCH_DIR);
    if (holdsBoth(dev)) return { kind: "dir", dir: dev, origin: "dev-checkout" };
  }
  return { kind: "builtin", reason: "not-found" };
}

// Never closed: unloading conpty.dll under a live PTY would crash the process.
let conptyHandle: unknown;
let conptyPreloaded = false;

/** What this process will load, from its real executable, files and environment. */
export function conptyChoice(): ConptyDirChoice {
  return resolveConptyDir({
    platform: process.platform,
    arch: process.arch,
    execDir: dirname(process.execPath),
    compiled,
    moduleDir: import.meta.dir,
    exists: existsSync,
    env: process.env,
  });
}

function preloadConpty(): void {
  if (conptyPreloaded) return;
  conptyPreloaded = true;
  const choice = conptyChoice();
  if (choice.kind === "builtin") {
    if (choice.reason === "env-override") log.info("ANTGRID_CONPTY=builtin: using the built-in console host");
    else if (choice.reason === "unsupported-arch") {
      log.warn(`no redistributable ConPTY is pinned for ${process.arch}; using the built-in console host`);
    } else if (choice.reason === "not-found") {
      log.warn(
        "redistributable ConPTY not found; using the built-in console host, so Indic text in full-screen programs may be corrupted (development: run `npm run setup`)",
      );
    }
    return;
  }
  const path = join(choice.dir, CONPTY_DLL);
  try {
    // Only the load matters; the symbol is declared because dlopen needs one.
    const { dlopen, FFIType } = require("bun:ffi") as typeof import("bun:ffi");
    conptyHandle = dlopen(path, {
      CreatePseudoConsole: {
        args: [FFIType.i32, FFIType.ptr, FFIType.ptr, FFIType.u32, FFIType.ptr],
        returns: FFIType.i32,
      },
    });
    log.info({ path, origin: choice.origin }, "using redistributable ConPTY");
  } catch (err) {
    log.warn({ path }, "redistributable ConPTY failed to load; using the built-in console host: %s", err);
  }
}

/** Test seam: whether a handle to the preloaded conpty.dll is being held. */
export function conptyPreloadHeld(): boolean {
  return conptyHandle !== undefined;
}

export function loadBunPty(): BunPty {
  if (bunPty) return bunPty;
  preloadConpty();
  const inherited = process.env[PTY_LIB_ENV];
  // bun-pty would use an existing inherited path itself, so leave that alone.
  const cached = compiled && !(inherited && existsSync(inherited)) ? materialisePtyLib() : null;
  if (cached) process.env[PTY_LIB_ENV] = cached;
  try {
    bunPty = require("bun-pty") as BunPty;
  } finally {
    // Left set, every PTY's shell would inherit a path into this build's cache,
    // and a bridge run from source in that shell would load the wrong library.
    if (cached) {
      if (inherited === undefined) delete process.env[PTY_LIB_ENV];
      else process.env[PTY_LIB_ENV] = inherited;
    }
  }
  return bunPty;
}

/**
 * Spawns a PTY whose environment is exactly `opts.env`, as node-pty's is.
 *
 * bun-pty 0.4.8 starts the child from this process's own environment and only
 * layers `opts.env` over it, so a key a caller removed (a parent Claude
 * session's, an inherited cert override) still reaches the child with this
 * process's value. Its native spawn reads that environment during the
 * synchronous call, so those keys are unset for just that call and put back
 * before any other JavaScript runs.
 */
export function spawnPty(file: string, args: string[], opts: PtySpawnOptions): ReturnType<BunPty["spawn"]> {
  const { spawn } = loadBunPty();
  const env = opts.env;
  if (!env) return spawn(file, args, opts);
  const withheld = Object.entries(process.env).filter(([key]) => !Object.hasOwn(env, key));
  for (const [key] of withheld) delete process.env[key];
  try {
    return spawn(file, args, opts);
  } finally {
    for (const [key, value] of withheld) process.env[key] = value;
  }
}

function embeddedPtyLibPath(): string {
  // Copied verbatim from bun-pty's own loader so the bundler resolves the SAME
  // asset (embedded once, not twice). The inline ternary is load-bearing: Bun
  // folds `process.platform`/`process.arch` at compile time and embeds only the
  // matching file (sursaone/bun-pty#19).
  // @ts-ignore - Bun's require returns the embedded path for a binary file
  return require(`bun-pty/rust-pty/target/release/${process.platform === "win32" ? "rust_pty.dll" : process.platform === "darwin" ? (process.arch === "arm64" ? "librust_pty_arm64.dylib" : "librust_pty.dylib") : process.arch === "arm64" ? "librust_pty_arm64.so" : "librust_pty.so"}`);
}

/** The cached copy's path, or null to let bun-pty extract its own: one leaked
 *  file, but terminals still work. */
function materialisePtyLib(): string | null {
  try {
    const embedded = embeddedPtyLibPath();
    const bytes = readFileSync(embedded);
    const digest = new Bun.CryptoHasher("sha256").update(bytes).digest("hex").slice(0, 16);
    const target = join(resolveAbDir(), "native", digest, `rust_pty${extname(embedded)}`);
    if (!holdsBytes(target, bytes)) {
      // Another bridge may win the race and hold the target loaded, which
      // Windows will not let us replace. Its copy is whole, so that is fine.
      try { atomicWriteFile(target, bytes, { dirMode: 0o700 }); } catch {}
    }
    return holdsBytes(target, bytes) ? target : null;
  } catch {
    return null;
  }
}

/** By content, not size: bun-pty swallows a failed dlopen, so a same-size bad
 *  copy accepted here would leave every launch unable to start a terminal. */
function holdsBytes(path: string, bytes: Buffer): boolean {
  try {
    return readFileSync(path).equals(bytes);
  } catch {
    return false;
  }
}
