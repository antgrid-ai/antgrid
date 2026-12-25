import { Database } from "bun:sqlite";
import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";

const MIGRATIONS = join(import.meta.dir, "..", "migrations");

export function openDatabase(path = process.env.DATABASE_PATH ?? "shop.db"): Database {
  const db = new Database(path, { create: true });
  db.run("PRAGMA journal_mode = WAL");
  db.run("CREATE TABLE IF NOT EXISTS applied_migrations (name TEXT PRIMARY KEY)");
  for (const name of readdirSync(MIGRATIONS).filter((f) => f.endsWith(".sql")).sort()) {
    if (db.query("SELECT 1 FROM applied_migrations WHERE name = ?").get(name)) continue;
    db.transaction(() => {
      db.exec(readFileSync(join(MIGRATIONS, name), "utf8"));
      db.run("INSERT INTO applied_migrations (name) VALUES (?)", [name]);
    })();
  }
  return db;
}
