import type { Database } from "bun:sqlite";

const SESSION_MS = 7 * 24 * 60 * 60 * 1000;

export interface Session {
  id: string;
  user_id: number;
  expires_at: number;
}

export function createSession(db: Database, userId: number): Session {
  const session = { id: crypto.randomUUID(), user_id: userId, expires_at: Date.now() + SESSION_MS };
  db.run("INSERT INTO sessions (id, user_id, expires_at) VALUES (?, ?, ?)", [session.id, userId, session.expires_at]);
  return session;
}

export function readSession(db: Database, id: string): Session | null {
  const session = db.query("SELECT * FROM sessions WHERE id = ?").get(id) as Session | null;
  return session && session.expires_at > Date.now() ? session : null;
}

export function endSession(db: Database, id: string): void {
  db.run("DELETE FROM sessions WHERE id = ?", [id]);
}
