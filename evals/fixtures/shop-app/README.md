# Parcel Shop

A small shop back office: sign-in, teams, orders and a settings page.
Bun, SQLite through `bun:sqlite`, no framework.

- `bun test` runs the tests.
- `bun run bench:login` fills a throwaway database and times sign-in.
- `bun run dev` starts one server on port 4000.

Migrations in `migrations/` run in order when a server starts.
Production files are in `deploy/`.
