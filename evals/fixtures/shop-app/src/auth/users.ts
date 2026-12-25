import type { Database } from "bun:sqlite";

export interface User {
  id: number;
  email: string;
  name: string;
  password_hash: string;
  created_at: number;
}

export function findUserByEmail(db: Database, email: string): User | undefined {
  const wanted = email.trim().toLowerCase();
  const users = db.query("SELECT * FROM users").all() as User[];
  return users.find((u) => u.email.trim().toLowerCase() === wanted);
}

export async function createUser(db: Database, input: { email: string; name: string; password: string }): Promise<number> {
  const hash = await Bun.password.hash(input.password, { algorithm: "bcrypt", cost: 6 });
  const { lastInsertRowid } = db.run(
    "INSERT INTO users (email, name, password_hash, created_at) VALUES (?, ?, ?, ?)",
    [input.email, input.name, hash, Date.now()],
  );
  return Number(lastInsertRowid);
}
