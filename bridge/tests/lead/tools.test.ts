import { afterEach, describe, expect, test } from "bun:test";
import { LEAD_TOOL_SPECS } from "../../src/lead/contracts";
import { LEAD_TOOLS } from "../../src/lead/tools";
import { makeRig, openLeadRow, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

describe("lead tools", () => {
  test("every spec has a command", () => {
    for (const spec of LEAD_TOOL_SPECS) expect(LEAD_TOOLS.has(spec.name)).toBe(true);
    expect(LEAD_TOOLS.size).toBe(LEAD_TOOL_SPECS.length);
  });

  test("get_state answers for the lead", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const r = await rig.call(id, "get_state");
    expect(r.ok).toBe(true);
    if (r.ok) expect(r.result).toHaveProperty("tasks");
  });

  test("a closed lead's secret stops working", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    await rig.svc.request({ kind: "close" } as never, { clientId: "d", local: true } as never);
    const r = await rig.call(id, "get_state");
    expect(r.ok === false && r.error.code).toBe("NOT_THE_LEAD");
  });
});
