import { afterEach, beforeEach, describe, expect, spyOn, test } from "bun:test";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import * as os from "node:os";
import { dirname, join } from "node:path";
import { withAgentHost, type AgentHostServices } from "../src/host";
import { resolveAgentEnv } from "../src/known-agents";

// Everything that decides which files Kilo treats as the user's own.
const USER_ENV = ["HOME", "USERPROFILE", "XDG_CONFIG_HOME", "KILO_CONFIG_DIR", "KILO_TUI_CONFIG"] as const;
const OFF = '{"attention":{"enabled":false}}';

const log = { trace() {}, debug() {}, info() {}, warn() {}, error() {}, fatal() {}, child: () => log } as unknown as AgentHostServices["logger"];
const host: AgentHostServices = {
  logger: log, stateDirectory: () => "unused", hookCommand: () => ({ binary: "unused", preargs: [] }),
  stripInheritedCertOverrides: (env) => env, killChildTree: async (child) => { child.kill(); },
};

let root: string;
let saved: Array<readonly [string, string | undefined]>;
let homedirSpy: ReturnType<typeof spyOn>;

beforeEach(() => {
  saved = USER_ENV.map((key) => [key, process.env[key]] as const);
  for (const key of USER_ENV) delete process.env[key];
  root = mkdtempSync(join(os.tmpdir(), "kilo-attention-"));
  process.env.HOME = process.env.USERPROFILE = join(root, "home");
  // On Linux, Bun's homedir() does not follow a HOME set at runtime, so without
  // this the tests would read the real home folder.
  homedirSpy = spyOn(os, "homedir").mockReturnValue(join(root, "home"));
});

afterEach(() => {
  homedirSpy.mockRestore();
  for (const [key, value] of saved) {
    if (value === undefined) delete process.env[key];
    else process.env[key] = value;
  }
  rmSync(root, { recursive: true, force: true });
});

function save(path: string, text: string): string {
  const file = join(root, path);
  mkdirSync(dirname(file), { recursive: true });
  writeFileSync(file, text);
  return file;
}

const launchEnv = () => withAgentHost(host, () => resolveAgentEnv("kilo", join(root, "ab")));

function expectAlertsOn() {
  const path = launchEnv().KILO_TUI_CONFIG;
  expect(path).toBeDefined();
  expect(JSON.parse(readFileSync(path!, "utf8"))).toEqual({ attention: { enabled: true } });
}

describe("Kilo's own alerts", () => {
  test("are turned on for a user with no Kilo settings", () => {
    expectAlertsOn();
  });

  // Kilo lets our file win over these, so the opt-out has to be read here.
  test.each([
    ["tui.json", OFF],
    ["tui.jsonc", '{\n  // quiet\n  "attention": { "enabled": false, },\n}'],
    ["tui.json", '{"attention":{"notifications":false}}'],
    ["tui.json", '{"tui":{"attention":{"enabled":false}}}'],
    ["tui.json", '{"attention":{"enabled":"false"}}'],
    ["tui.json", '{"attention":false}'],
    ["tui.json", '{ "attention": { "enabled": false'],
  ])("stay off for an opt-out saved in the global %s: %s", (name, text) => {
    save(`home/.config/kilo/${name}`, text);
    expect(launchEnv()).toEqual({});
  });

  test.each([
    ['{"theme":"kilo"}'],
    ['{"attention":{"enabled":true}}'],
    ['{"attention":{"notifications":true}}'],
    ['{"attention":{"sound":false,"volume":0.1}}'],
    ["// nothing here yet"],
    [""],
    ["{ broken"],
  ])("stay on when the global settings do not turn them off: %s", (text) => {
    save("home/.config/kilo/tui.json", text);
    expectAlertsOn();
  });

  test("follow the last global file Kilo reads when two disagree", () => {
    save("home/.config/kilo/tui.json", OFF);
    save("home/.config/kilo/tui.jsonc", '{"attention":{"enabled":true}}');
    expectAlertsOn();
  });

  test("honor XDG_CONFIG_HOME, and only it, when it is set", () => {
    process.env.XDG_CONFIG_HOME = join(root, "xdg");
    save("home/.config/kilo/tui.json", OFF);
    expectAlertsOn();
    save("xdg/kilo/tui.json", OFF);
    expect(launchEnv()).toEqual({});
  });

  test.each([["home/.kilo"], ["home/.kilocode"], ["own-dir"]])("stay off for an opt-out saved in %s", (dir) => {
    process.env.KILO_CONFIG_DIR = join(root, "own-dir");
    save(`${dir}/tui.json`, '{"attention":{"notifications":false}}');
    expect(launchEnv()).toEqual({});
  });

  test("leave the user's own KILO_TUI_CONFIG alone", () => {
    process.env.KILO_TUI_CONFIG = join(root, "mine.json");
    expect(launchEnv()).toEqual({});
  });

  test("never change the user's file", () => {
    const file = save("home/.config/kilo/tui.jsonc", '{ "attention": { "sound": false, } } // mine');
    launchEnv();
    expect(readFileSync(file, "utf8")).toBe('{ "attention": { "sound": false, } } // mine');
  });
});
