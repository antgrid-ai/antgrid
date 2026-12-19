import { readdirSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

// `pip install --user` puts console scripts in a per-interpreter folder that no
// default PATH names: %APPDATA%\Python\Python3xx\Scripts on Windows,
// ~/.local/bin elsewhere (and ~/Library/Python/3.x/bin on macOS).
export function vibeDiscoveryPaths(
  platform: NodeJS.Platform = process.platform,
  env: NodeJS.ProcessEnv = process.env,
  home: string = homedir(),
): string[] {
  const versioned = (root: string, leaf: string, pattern: RegExp): string[] => {
    try {
      return readdirSync(root).filter((d) => pattern.test(d)).sort().reverse().map((d) => join(root, d, leaf));
    } catch { return []; }
  };
  if (platform === "win32") {
    const appData = env.APPDATA ?? join(home, "AppData", "Roaming");
    return versioned(join(appData, "Python"), "Scripts", /^Python\d+$/i);
  }
  if (platform === "darwin") {
    return [join(home, ".local", "bin"), ...versioned(join(home, "Library", "Python"), "bin", /^\d+\.\d+$/)];
  }
  return [join(home, ".local", "bin")];
}
