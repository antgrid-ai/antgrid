import type { Database } from "bun:sqlite";
import { login } from "./auth/login";
import { endSession, readSession } from "./auth/sessions";
import { membershipsOf } from "./auth/teams";
import { createUser, type User } from "./auth/users";
import { exportOrdersCsv } from "./orders/export";
import { settingsPage } from "./web/settings";

const sessionId = (req: Request) => /(?:^|; )sid=([^;]+)/.exec(req.headers.get("cookie") ?? "")?.[1];

export function createHandler(db: Database) {
  return async (req: Request): Promise<Response> => {
    const { pathname, searchParams } = new URL(req.url);

    if (req.method === "POST" && pathname === "/sign-up") {
      const body = (await req.json()) as { email: string; name: string; password: string };
      return Response.json({ id: await createUser(db, body) }, { status: 201 });
    }
    if (req.method === "POST" && pathname === "/login") {
      const body = (await req.json()) as { email: string; password: string };
      const result = await login(db, body.email, body.password);
      if (!result) return new Response("Wrong email or password", { status: 401 });
      return Response.json(
        { user: result.user, teams: result.teams },
        { headers: { "set-cookie": `sid=${result.session.id}; HttpOnly; Secure; Path=/` } },
      );
    }
    if (req.method === "POST" && pathname === "/api/mobile/login") {
      const { mobileLogin } = await import("./auth/mobile");
      const body = (await req.json()) as { email: string; password: string };
      const result = await mobileLogin(db, body.email, body.password);
      return result ? Response.json(result) : new Response("Wrong email or password", { status: 401 });
    }

    const session = readSession(db, sessionId(req) ?? "");
    if (!session) return new Response("Sign in first", { status: 401 });
    const user = db.query("SELECT * FROM users WHERE id = ?").get(session.user_id) as User;

    if (req.method === "POST" && pathname === "/logout") {
      endSession(db, session.id);
      return new Response(null, { status: 204 });
    }
    if (pathname === "/settings") {
      return new Response(settingsPage(user), { headers: { "content-type": "text/html" } });
    }
    if (pathname === "/orders.csv") {
      const teamId = Number(searchParams.get("team"));
      if (!membershipsOf(db, user.id).some((m) => m.teamId === teamId)) return new Response("Not your team", { status: 403 });
      return new Response(exportOrdersCsv(db, teamId), { headers: { "content-type": "text/csv" } });
    }
    return new Response("Not found", { status: 404 });
  };
}
