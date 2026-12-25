import type { Database } from "bun:sqlite";
import { SignJWT } from "jose";
import { login } from "./login";

const secret = new TextEncoder().encode(process.env.MOBILE_TOKEN_SECRET ?? "development-only");

/** The mobile app keeps a signed token instead of a cookie. */
export async function mobileLogin(db: Database, email: string, password: string) {
  const result = await login(db, email, password);
  if (!result) return null;
  const token = await new SignJWT({ sid: result.session.id })
    .setProtectedHeader({ alg: "HS256" })
    .setExpirationTime("7d")
    .sign(secret);
  return { token, user: result.user, teams: result.teams };
}
