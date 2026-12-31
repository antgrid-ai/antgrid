import { InlineNotification } from "./carbon.js";

export function RelayUnreachable() {
  return (
    <InlineNotification kind="error" standing>
      Could not reach the relay. Check RELAY_INTERNAL_URL / secret.
    </InlineNotification>
  );
}
