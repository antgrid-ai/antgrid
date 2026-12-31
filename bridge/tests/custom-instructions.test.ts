import { afterEach, beforeEach, describe, expect, spyOn, test } from "bun:test";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  CUSTOM_INSTRUCTIONS_MAX, CustomInstructionsError, readCustomInstructions, saveCustomInstructions,
} from "../src/custom-instructions";
import { HostServer } from "../src/host-server";
import { __setRootForTest } from "../src/logger";
import { MessageBus } from "../src/message-bus";
import { createMessage } from "../src/protocol";
import type { RemoteHostConnection } from "../src/remote-host-connection";

let abDir: string;
beforeEach(() => { abDir = mkdtempSync(join(tmpdir(), "antgrid-custom-instructions-")); });
afterEach(() => { rmSync(abDir, { recursive: true, force: true, maxRetries: 10, retryDelay: 50 }); });

const path = () => join(abDir, "agents", "custom-instructions.json");
const write = (content: string) => {
  mkdirSync(join(abDir, "agents"), { recursive: true });
  writeFileSync(path(), content);
};
const save = (text: string, revision: string) => saveCustomInstructions(abDir, { text, revision });
const failureCode = (run: () => unknown) => {
  try { run(); } catch (error) { return (error as CustomInstructionsError).code; }
  return undefined;
};

describe("store", () => {
  test("a missing file reads as no text", () => {
    expect(readCustomInstructions(abDir)).toEqual({ ok: true, text: "", revision: "none" });
  });

  test.each([
    ["bad JSON", "{not json"],
    ["an unknown version", JSON.stringify({ version: 2, text: "x" })],
    ["a wrong shape", JSON.stringify({ version: 1 })],
    ["a text over the limit", JSON.stringify({ version: 1, text: "a".repeat(CUSTOM_INSTRUCTIONS_MAX + 1) })],
  ])("%s is unreadable, and is never written over", (_name, content) => {
    write(content);
    expect(readCustomInstructions(abDir)).toEqual({ ok: false });
    expect(failureCode(() => save("new", "none"))).toBe("UNREADABLE");
    expect(readFileSync(path(), "utf8")).toBe(content);
  });

  test("a path that cannot be read as a file is unreadable, not missing", () => {
    mkdirSync(path(), { recursive: true });
    expect(readCustomInstructions(abDir)).toEqual({ ok: false });
  });

  test("line endings become LF and the ends are trimmed", () => {
    const saved = save("  one\r\ntwo\rthree \r\n", "none");
    expect(saved).toMatchObject({ saved: true, text: "one\ntwo\nthree" });
    expect(saved.revision).toMatch(/^[0-9a-f]{16}$/);
    expect(readCustomInstructions(abDir)).toEqual({ ok: true, text: saved.text, revision: saved.revision });
  });

  test("a too long text is refused and the stored one stays", () => {
    const first = save("a".repeat(CUSTOM_INSTRUCTIONS_MAX), "none");
    expect(first.saved).toBe(true);
    expect(failureCode(() => save("b".repeat(CUSTOM_INSTRUCTIONS_MAX + 1), first.revision))).toBe("TOO_LONG");
    expect(readCustomInstructions(abDir)).toMatchObject({ text: first.text });
  });

  test("an edit of an older copy is refused with the current one", () => {
    const first = save("first", "none");
    const second = save("second", first.revision);
    expect(save("third", first.revision)).toEqual({ saved: false, text: "second", revision: second.revision });
    expect(readCustomInstructions(abDir)).toMatchObject({ text: "second" });
    // Saying what is already stored is not a conflict.
    expect(save("second\n", first.revision)).toEqual({ saved: true, text: "second", revision: second.revision });
    expect(save("", second.revision)).toEqual({ saved: true, text: "", revision: "none" });
  });
});

describe("requests", () => {
  const SECRET = "ship it on fridays only";
  let previous: string | undefined;
  let host: HostServer;
  let logged: string[];

  beforeEach(async () => {
    previous = process.env.ANTGRID_DIR;
    process.env.ANTGRID_DIR = abDir;
    logged = [];
    __setRootForTest({ write: (line: string) => { logged.push(line); } });
    host = new HostServer({ desktopOwned: true });
    spyOn(host, "buildToolsAdvertisement").mockResolvedValue([]);
  });
  afterEach(async () => {
    await host.shutdown();
    __setRootForTest(process.stdout, "info");
    if (previous === undefined) delete process.env.ANTGRID_DIR; else process.env.ANTGRID_DIR = previous;
  });

  const rpc = (params: object) =>
    createMessage("request", { requestId: "instructions", method: "customInstructions.request", params });
  const phone = async (params: object, peerId?: string) => await host.handleCustomInstructionsRpc(rpc(params), peerId) as any;

  test("the loopback verb reads and saves with remote access off, and no failure repeats the text", async () => {
    const control = await host.startControlPlane();
    const post = async (request: object) => (await (await fetch(`http://127.0.0.1:${control.port}/control`, {
      method: "POST", headers: { authorization: `Bearer ${control.token}`, "content-type": "application/json" },
      body: JSON.stringify({ id: "ci", type: "custom-instructions:request", request }),
    })).json()) as any;

    const saved = (await post({ op: "set", text: SECRET, revision: "none" })).result;
    expect(saved).toMatchObject({ saved: true, text: SECRET });
    expect((await post({ op: "get" })).result).toEqual({ text: SECRET, revision: saved.revision });

    const tooLong = await post({ op: "set", text: SECRET.repeat(200), revision: saved.revision });
    expect(tooLong.error.code).toBe("TOO_LONG");
    const malformed = await post({ op: "set", text: SECRET });
    expect(malformed.ok).toBe(false);
    write(`{"version":1,"text":"${SECRET}`);
    const unreadable = await post({ op: "get" });
    expect(unreadable.error.code).toBe("UNREADABLE");

    expect(JSON.stringify([tooLong, malformed, unreadable])).not.toContain(SECRET);
    expect(logged.join("")).not.toContain(SECRET);
  });

  test("a phone needs a live lease, account trust and remote access, and only the asker is answered", async () => {
    await host.startControlPlane();
    let trusted = true;
    let live = true;
    const sent: { frame: any; target: unknown }[] = [];
    (host as unknown as { controlPlaneRelay: RemoteHostConnection }).controlPlaneRelay = {
      isPeerAuthorized: () => live,
      authorizeDevice: async () => trusted,
      sendOnChannel: (frame: unknown, _channel: unknown, target: unknown) => { sent.push({ frame, target }); },
      close: async () => {}, recheckAuthorization: () => {},
    } as unknown as RemoteHostConnection;
    const set = { op: "set", text: SECRET, revision: "none" };
    const refused = async (peerId?: string) => expect((await phone(set, peerId)).error.code).toBe("FORBIDDEN");

    await refused("phone#machine");
    await host.handleRemoteAccessVerb({ id: "enable", type: "mobile-access:set", enabled: true });
    trusted = false;
    await refused("phone#machine");
    trusted = true;
    live = false;
    await refused("phone#machine");
    live = true;
    await refused(undefined);
    expect(existsSync(path())).toBe(false);
    expect((await phone({ op: "drop" }, "phone#machine")).error.code).toBe("INVALID_ARGUMENT");

    const bus = new MessageBus();
    let broadcast = false;
    bus.subscribe({ deliver: () => { broadcast = true; } });
    host.dispatchControlPlaneInbound(rpc(set), "control", bus, "phone#machine");
    for (let attempt = 0; sent.length === 0 && attempt < 100; attempt++) await Bun.sleep(10);
    expect(sent).toHaveLength(1);
    expect(sent[0]!.target).toEqual({ kind: "peer", peerId: "phone#machine" });
    expect(sent[0]!.frame.result).toMatchObject({ saved: true, text: SECRET });
    expect(broadcast).toBe(false);
    expect(logged.join("")).not.toContain(SECRET);
  });
});
