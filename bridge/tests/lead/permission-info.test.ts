import { expect, test } from "bun:test";
import { permissionInfoFrom } from "../../src/lead/core-binding";
import { createMessage } from "./core-rig";

const options = [{ optionId: "ok", label: "Allow", kind: "allow_once" as const }];

// A long command reaches the bridge as the detail under a short title; the
// approval card shows what is run, not "Run command?".
test("a permission request's detail is what the Lead's approval shows", () => {
  const withDetail = createMessage("agent:permission-request", {
    sessionId: "s1", permissionId: "p1", title: "Run command?", detail: "cat > a.txt <<EOF\nhi\nEOF", options,
  });
  expect(permissionInfoFrom(withDetail as never).title).toBe("cat > a.txt <<EOF\nhi\nEOF");
  const plain = createMessage("agent:permission-request", { sessionId: "s1", permissionId: "p2", title: "Edit a.txt", options });
  expect(permissionInfoFrom(plain as never).title).toBe("Edit a.txt");
});

test("a permission request carries its command text and nothing that classifies it", () => {
  const msg = createMessage("agent:permission-request", {
    sessionId: "s1", permissionId: "p3", title: "Run", command: "bun test", commandShell: "powershell", commandExact: true, options,
  } as never);
  const info = permissionInfoFrom(msg as never);
  expect(info.command).toBe("bun test");
  expect("commandShell" in info).toBe(false);
  expect("commandExact" in info).toBe(false);
});
