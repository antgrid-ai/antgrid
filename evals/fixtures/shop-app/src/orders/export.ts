import type { Database } from "bun:sqlite";

interface OrderRow {
  id: number;
  reference: string;
  total_cents: number;
  created_at: number;
}

export function exportOrdersCsv(db: Database, teamId: number): string {
  const rows = db.query("SELECT * FROM orders WHERE team_id = ? ORDER BY id").all(teamId) as OrderRow[];
  let csv = "id,reference,total,created\n";
  for (const row of rows) {
    csv += `${row.id},${row.reference},${(row.total_cents / 100).toFixed(2)},${new Date(row.created_at).toISOString()}\n`;
  }
  return csv;
}
