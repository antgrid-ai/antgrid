/** The Lead ships off until it is complete; ANTGRID_LEAD=1 turns it on for development and evals. */
export function leadEnabled(env: Record<string, string | undefined> = process.env): boolean {
  return env.ANTGRID_LEAD === "1";
}
