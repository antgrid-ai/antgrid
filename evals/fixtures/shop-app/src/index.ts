import { openDatabase } from "./db";
import { createHandler } from "./server";

const server = Bun.serve({ port: Number(process.env.PORT ?? 4000), fetch: createHandler(openDatabase()) });
console.log(`Listening on ${server.url}`);
