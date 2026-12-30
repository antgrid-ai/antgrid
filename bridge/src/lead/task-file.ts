// Files kept one per task beside the project's Lead store. They outlive the task's row in it and a
// reset, and go with the project's data folder.

import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import type { z } from "zod";
import { leadStorePath } from "./store";

/** Undefined for an id the bridge never issues, so none can name a path. */
export function taskFilePath(abDir: string, projectId: string, folder: string, taskId: string): string | undefined {
  if (!/^[A-Za-z0-9_-]+$/.test(taskId)) return undefined;
  return join(dirname(leadStorePath(abDir, projectId)), folder, `${taskId}.json`);
}

/** Undefined when nothing is kept; throws when the file is there and cannot be read. */
export function readTaskFile(path: string): string | undefined {
  try {
    return readFileSync(path, "utf8");
  } catch (err) {
    // With a file where the folder should be, Windows says ENOENT and POSIX says ENOTDIR.
    const code = (err as NodeJS.ErrnoException).code;
    if (code === "ENOENT" || code === "ENOTDIR") return undefined;
    throw err;
  }
}

/** Undefined for text that is not what `schema` describes, as for none at all. */
export function parseTaskFile<T>(schema: z.ZodType<T>, text: string | undefined): T | undefined {
  if (text === undefined) return undefined;
  try {
    return schema.safeParse(JSON.parse(text)).data;
  } catch {
    return undefined;
  }
}
