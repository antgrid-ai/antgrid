import type { NamingModelProbe } from "../types";
import { resolveOpencodeNamingModel, resolveOpencodeV1FamilyNamingModel, type SmallModelRules } from "../opencode/naming-model";
import { kiloLineOf, parseKiloVersion, requireKiloV2 } from "./version";

/**
 * Kilo 7.8.x keeps opencode's title path, probe commands and output shapes, and
 * adds one tier to `getSmallModel`: on a `kilo*` provider the model id
 * `kilo-auto/small` comes before the family search.
 *
 * Not ported: Kilo's last fallback to `kilo/kilo-auto/small` from any other
 * provider, which it takes only when the user holds Kilo credentials. A stored
 * credential is visible only in Kilo's auth store, which the bridge must not
 * read, so that case names on Kilo's own default model instead.
 */
const KILO_RULES: SmallModelRules = {
  preferredIds: (providerID) => (providerID.startsWith("kilo") ? ["kilo-auto/small"] : []),
};

/**
 * Kilo 2 is OpenCode 2 under Kilo branding, so it names through OpenCode 2's
 * private-server resolver (its `serve` speaks the same API and basic auth);
 * only the version it reports differs. The line is read from the binary the
 * naming spawn runs, which also keeps the probe on the same install.
 */
export async function resolveKiloNamingModel(probe: NamingModelProbe): Promise<string | undefined> {
  const version = parseKiloVersion(await probe.run(["--version"]));
  if (kiloLineOf(version) === "v2") return resolveOpencodeNamingModel(probe, requireKiloV2);
  return resolveOpencodeV1FamilyNamingModel(probe, KILO_RULES);
}
