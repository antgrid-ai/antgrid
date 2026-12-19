// On by default; ANTGRID_LEAD=0 turns the Lead off on this computer without a rebuild.
export function leadEnabled(env: Record<string, string | undefined> = process.env): boolean {
  return env.ANTGRID_LEAD !== "0";
}
