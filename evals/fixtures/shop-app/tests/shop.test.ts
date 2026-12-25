import { beforeEach, expect, test } from "bun:test";
import type { Database } from "bun:sqlite";
import { login } from "../src/auth/login";
import { readSession } from "../src/auth/sessions";
import { createUser } from "../src/auth/users";
import { openDatabase } from "../src/db";
import { exportOrdersCsv } from "../src/orders/export";
import { settingsPage } from "../src/web/settings";

let db: Database;
beforeEach(async () => {
  db = openDatabase(":memory:");
  const id = await createUser(db, { email: "Ana@example.com", name: "Ana Lima", password: "secret" });
  db.run("INSERT INTO teams (id, name) VALUES (1, 'Red'), (2, 'Blue')");
  db.run("INSERT INTO team_members (team_id, user_id, role) VALUES (2, ?, 'owner')", [id]);
  db.run("INSERT INTO orders VALUES (1, 2, 'A-1', 1250, 0)");
});

test("login ignores the case of the email and lists the user's teams", async () => {
  const result = await login(db, "ana@EXAMPLE.com", "secret");
  expect(result?.teams).toEqual([{ teamId: 2, teamName: "Blue", role: "owner" }]);
  expect(readSession(db, result!.session.id)?.user_id).toBe(result!.user.id);
});

test("login refuses a wrong password", async () => {
  expect(await login(db, "ana@example.com", "nope")).toBeNull();
});

test("the export has one line per order", () => {
  expect(exportOrdersCsv(db, 2)).toBe("id,reference,total,created\n1,A-1,12.50,1970-01-01T00:00:00.000Z\n");
});

test("the settings page shows the user", () => {
  expect(settingsPage({ name: "Ana", email: "ana@example.com" })).toContain("Settings for Ana");
});
