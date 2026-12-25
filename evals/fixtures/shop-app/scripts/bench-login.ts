import { login } from "../src/auth/login";
import { createUser } from "../src/auth/users";
import { openDatabase } from "../src/db";

const db = openDatabase(":memory:");
const USERS = 50_000;
const TEAMS = 5_000;

db.transaction(() => {
  const user = db.prepare("INSERT INTO users (email, name, password_hash, created_at) VALUES (?, ?, 'x', 0)");
  for (let i = 0; i < USERS; i++) user.run(`user${i}@example.com`, `User ${i}`);
  const team = db.prepare("INSERT INTO teams (name) VALUES (?)");
  for (let i = 0; i < TEAMS; i++) team.run(`Team ${i}`);
})();
const id = await createUser(db, { email: "ana@example.com", name: "Ana", password: "correct horse" });
db.run("INSERT INTO team_members (team_id, user_id, role) VALUES (1, ?, 'owner')", [id]);

const ROUNDS = 20;
const started = performance.now();
for (let i = 0; i < ROUNDS; i++) await login(db, "ana@example.com", "correct horse");
console.log(`login: ${((performance.now() - started) / ROUNDS).toFixed(1)} ms average over ${ROUNDS}`);
