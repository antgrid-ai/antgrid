import type { Database } from "bun:sqlite";
import { createSession, type Session } from "./sessions";
import { membershipsOf, type Membership } from "./teams";
import { findUserByEmail } from "./users";

export interface LoginResult {
  session: Session;
  user: { id: number; email: string; name: string };
  teams: Membership[];
}

export async function login(db: Database, email: string, password: string): Promise<LoginResult | null> {
  const user = findUserByEmail(db, email);
  if (!user || !(await Bun.password.verify(password, user.password_hash))) return null;
  return {
    session: createSession(db, user.id),
    user: { id: user.id, email: user.email, name: user.name },
    teams: membershipsOf(db, user.id),
  };
}
