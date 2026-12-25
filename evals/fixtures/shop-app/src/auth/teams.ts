import type { Database } from "bun:sqlite";

export interface Membership {
  teamId: number;
  teamName: string;
  role: string;
}

export function membershipsOf(db: Database, userId: number): Membership[] {
  const teams = db.query("SELECT id, name FROM teams").all() as { id: number; name: string }[];
  const result: Membership[] = [];
  for (const team of teams) {
    const row = db
      .query("SELECT role FROM team_members WHERE team_id = ? AND user_id = ?")
      .get(team.id, userId) as { role: string } | null;
    if (row) result.push({ teamId: team.id, teamName: team.name, role: row.role });
  }
  return result;
}
