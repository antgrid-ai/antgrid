import { afterAll, expect, test } from "bun:test";
import { createHash } from "node:crypto";
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { deflateRawSync } from "node:zlib";
import { PinSchema, fetchConpty, loadPin, readZipEntry, type ConptyPin } from "./fetch-conpty";

const tempRoot = mkdtempSync(join(tmpdir(), "antgrid-conpty-test-"));
afterAll(() => rmSync(tempRoot, { recursive: true, force: true }));

const sha = (b: Uint8Array) => createHash("sha256").update(b).digest("hex");

function crc32(data: Uint8Array): number {
  let c = ~0;
  for (const byte of data) {
    c ^= byte;
    for (let k = 0; k < 8; k++) c = (c >>> 1) ^ (0xedb88320 & -(c & 1));
  }
  return ~c >>> 0;
}

function buildZip(entries: { name: string; data: Buffer; deflate: boolean }[]): Buffer {
  const locals: Buffer[] = [];
  const centrals: Buffer[] = [];
  let offset = 0;
  for (const e of entries) {
    const body = e.deflate ? deflateRawSync(e.data) : e.data;
    const name = Buffer.from(e.name);
    const local = Buffer.alloc(30);
    local.writeUInt32LE(0x04034b50, 0);
    local.writeUInt16LE(20, 4);
    local.writeUInt16LE(e.deflate ? 8 : 0, 8);
    local.writeUInt32LE(crc32(e.data), 14);
    local.writeUInt32LE(body.length, 18);
    local.writeUInt32LE(e.data.length, 22);
    local.writeUInt16LE(name.length, 26);
    locals.push(local, name, body);
    const central = Buffer.alloc(46);
    central.writeUInt32LE(0x02014b50, 0);
    central.writeUInt16LE(20, 4);
    central.writeUInt16LE(20, 6);
    central.writeUInt16LE(e.deflate ? 8 : 0, 10);
    central.writeUInt32LE(crc32(e.data), 16);
    central.writeUInt32LE(body.length, 20);
    central.writeUInt32LE(e.data.length, 24);
    central.writeUInt16LE(name.length, 28);
    central.writeUInt32LE(offset, 42);
    centrals.push(central, name);
    offset += 30 + name.length + body.length;
  }
  const cd = Buffer.concat(centrals);
  const eocd = Buffer.alloc(22);
  eocd.writeUInt32LE(0x06054b50, 0);
  eocd.writeUInt16LE(entries.length, 8);
  eocd.writeUInt16LE(entries.length, 10);
  eocd.writeUInt32LE(cd.length, 12);
  eocd.writeUInt32LE(offset, 16);
  return Buffer.concat([...locals, cd, eocd]);
}

const dll = Buffer.from("fake conpty dll ".repeat(200));
const exe = Buffer.from("fake openconsole exe");
const zip = buildZip([
  { name: "other/readme.txt", data: Buffer.from("hi"), deflate: true },
  { name: "runtimes/win-x64/native/conpty.dll", data: dll, deflate: true },
  { name: "build/native/runtimes/x64/OpenConsole.exe", data: exe, deflate: false },
]);

function pinFor(zipBytes: Buffer, overrides: Partial<{ dll: string; exe: string }> = {}): ConptyPin {
  return {
    package: "Test.Pkg",
    version: "1.0.0",
    url: "https://example.invalid/pkg.nupkg",
    sha256: sha(zipBytes),
    arches: {
      "win32-x64": {
        "conpty.dll": { entry: "runtimes/win-x64/native/conpty.dll", sha256: overrides.dll ?? sha(dll) },
        "OpenConsole.exe": {
          entry: "build/native/runtimes/x64/OpenConsole.exe",
          sha256: overrides.exe ?? sha(exe),
        },
      },
    },
  };
}

let seq = 0;
const freshDir = () => join(tempRoot, `d${seq++}`);

test("reads stored and deflate entries", () => {
  expect(readZipEntry(zip, "runtimes/win-x64/native/conpty.dll").equals(dll)).toBe(true);
  expect(readZipEntry(zip, "build/native/runtimes/x64/OpenConsole.exe").equals(exe)).toBe(true);
  expect(() => readZipEntry(zip, "missing")).toThrow(/not found/);
  expect(() => readZipEntry(Buffer.from("garbage"), "x")).toThrow(/not a zip/);
});

test("fetches, verifies and writes both files, then reports up to date", async () => {
  const out = freshDir();
  let downloads = 0;
  const download = async () => (downloads++, new Uint8Array(zip));
  const pin = pinFor(zip);
  expect(await fetchConpty({ pin, arch: "win32-x64", outDir: out, download })).toBe("fetched");
  expect(readFileSync(join(out, "conpty.dll")).equals(dll)).toBe(true);
  expect(readFileSync(join(out, "OpenConsole.exe")).equals(exe)).toBe(true);
  expect(await fetchConpty({ pin, arch: "win32-x64", outDir: out, download })).toBe("up-to-date");
  expect(downloads).toBe(1);
});

test("reuses a cache whose hash matches and ignores a corrupt one", async () => {
  const cache = freshDir();
  const pin = pinFor(zip);
  const download = async () => new Uint8Array(zip);
  await fetchConpty({ pin, arch: "win32-x64", outDir: freshDir(), cacheDir: cache, download });
  expect(existsSync(join(cache, "1.0.0.nupkg"))).toBe(true);
  const noNetwork = async (): Promise<Uint8Array> => {
    throw new Error("network used");
  };
  await fetchConpty({ pin, arch: "win32-x64", outDir: freshDir(), cacheDir: cache, download: noNetwork });
  writeFileSync(join(cache, "1.0.0.nupkg"), "corrupt");
  await fetchConpty({ pin, arch: "win32-x64", outDir: freshDir(), cacheDir: cache, download });
  expect(sha(readFileSync(join(cache, "1.0.0.nupkg")))).toBe(pin.sha256);
});

test("rejects a nupkg hash mismatch and writes nothing", async () => {
  const out = freshDir();
  const pin = { ...pinFor(zip), sha256: "0".repeat(64) };
  await expect(
    fetchConpty({ pin, arch: "win32-x64", outDir: out, download: async () => new Uint8Array(zip) }),
  ).rejects.toThrow(/nupkg sha256 mismatch/);
  expect(existsSync(out)).toBe(false);
});

test("rejects an extracted file hash mismatch and writes nothing", async () => {
  const out = freshDir();
  const pin = pinFor(zip, { exe: "1".repeat(64) });
  await expect(
    fetchConpty({ pin, arch: "win32-x64", outDir: out, download: async () => new Uint8Array(zip) }),
  ).rejects.toThrow(/OpenConsole.exe sha256 mismatch/);
  expect(existsSync(join(out, "conpty.dll"))).toBe(false);
});

test("replaces a file with the wrong hash", async () => {
  const out = freshDir();
  const pin = pinFor(zip);
  const download = async () => new Uint8Array(zip);
  await fetchConpty({ pin, arch: "win32-x64", outDir: out, download });
  writeFileSync(join(out, "conpty.dll"), "tampered");
  expect(await fetchConpty({ pin, arch: "win32-x64", outDir: out, download })).toBe("fetched");
  expect(readFileSync(join(out, "conpty.dll")).equals(dll)).toBe(true);
});

test("rejects an unknown arch", async () => {
  await expect(
    fetchConpty({ pin: pinFor(zip), arch: "win32-arm64", outDir: freshDir() }),
  ).rejects.toThrow(/no ConPTY pin for arch/);
});

test("the committed pin validates and malformed pins are rejected", () => {
  const pin = loadPin();
  expect(Object.keys(pin.arches)).toEqual(["win32-x64"]);
  expect(PinSchema.safeParse({ ...pin, sha256: "xyz" }).success).toBe(false);
  expect(PinSchema.safeParse({ ...pin, url: "not a url" }).success).toBe(false);
  expect(PinSchema.safeParse({ ...pin, arches: { "win32-x64": {} } }).success).toBe(false);
});
