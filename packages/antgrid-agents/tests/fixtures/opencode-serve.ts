/** A built-in plugin as OpenCode 2 lists it. From 2.4 a location fills its
 *  model catalog and default only once its plugin list is non-empty. */
export const BUILTIN_PLUGIN = { id: "opencode.tool.input.repair", source: { type: "builtin" }, features: { server: true }, state: { status: "active" } };

/** Answers an OpenCode 2 location route the way the server wraps its data. */
export const locatedIn = (directory: string) => (data: unknown) => Response.json({ location: { directory }, data });

/** A spawn's full command line. On Windows the argv is cmd.exe's and the
 *  command itself travels quoted in ANTGRID_CMDLINE. */
export const commandLine = (cmd: string[], env?: Record<string, string>) => [...cmd, env?.ANTGRID_CMDLINE ?? ""].join(" ");

/** A fake `opencode serve` process: it announces a loopback server answering
 *  with `fetch`, and stops that server when killed. */
export function fakeServeProcess(fetch: (request: Request) => Response, onKill?: () => void) {
  const server = Bun.serve({ hostname: "127.0.0.1", port: 0, fetch });
  let exit!: (code: number) => void;
  return {
    stdout: new Response(`opencode server listening on ${server.url.origin}\n`).body,
    stderr: new Response("").body,
    exited: new Promise<number>((resolve) => { exit = resolve; }),
    kill() { onKill?.(); void server.stop(true); exit(0); },
  };
}
