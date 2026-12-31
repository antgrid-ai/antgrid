import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { z } from "zod";
import { atomicWriteFile } from "./discovery";

/**
 * One free text per machine saying how the user likes to work.
 *
 * Every call reads the file: several callers in one host share it, and a cached
 * copy would go stale behind a save. The text never goes into a log line or an
 * error message.
 */

/** Counted in UTF-16 units, the unit the app's Dart counter uses. */
export const CUSTOM_INSTRUCTIONS_MAX = 2000;

/** The revision of an empty text. */
export const NO_CUSTOM_INSTRUCTIONS = "none";

export interface CustomInstructions {
  text: string;
  /** Names one version of the text, so a save can say which copy it edited. */
  revision: string;
}

export type CustomInstructionsRead = ({ ok: true } & CustomInstructions) | { ok: false };

export type CustomInstructionsErrorCode = "TOO_LONG" | "UNREADABLE" | "FORBIDDEN";

export class CustomInstructionsError extends Error {
  constructor(readonly code: CustomInstructionsErrorCode, message: string) {
    super(message);
    this.name = "CustomInstructionsError";
  }
}

export const CustomInstructionsRequestSchema = z.discriminatedUnion("op", [
  z.object({ op: z.literal("get") }),
  // No length cap here: the store's own check answers TOO_LONG.
  z.object({ op: z.literal("set"), text: z.string(), revision: z.string() }),
]);

const FileSchema = z.object({ version: z.literal(1), text: z.string().max(CUSTOM_INSTRUCTIONS_MAX) });

function filePath(abDir: string): string {
  return join(abDir, "agents", "custom-instructions.json");
}

function withRevision(text: string): CustomInstructions {
  const revision = text === "" ? NO_CUSTOM_INSTRUCTIONS : createHash("sha256").update(text).digest("hex").slice(0, 16);
  return { text, revision };
}

/** A missing file means nothing was written. Anything else that cannot be read
 *  is NOT an empty text: that would tell the Lead the user removed it, and let
 *  a save write over it. */
export function readCustomInstructions(abDir: string): CustomInstructionsRead {
  try {
    const file = FileSchema.parse(JSON.parse(readFileSync(filePath(abDir), "utf8")));
    return { ok: true, ...withRevision(file.text) };
  } catch (error) {
    if ((error as NodeJS.ErrnoException)?.code === "ENOENT") return { ok: true, ...withRevision("") };
    return { ok: false };
  }
}

function readOrThrow(abDir: string): CustomInstructions {
  const read = readCustomInstructions(abDir);
  if (!read.ok) throw new CustomInstructionsError("UNREADABLE", "The custom instructions file on this machine could not be read.");
  return { text: read.text, revision: read.revision };
}

/** Writes only when `revision` still names the stored copy; otherwise answers
 *  with that copy and `saved: false`, unless it already says the same. */
export function saveCustomInstructions(
  abDir: string,
  edit: CustomInstructions,
): { saved: boolean } & CustomInstructions {
  const text = edit.text.replace(/\r\n?/g, "\n").trim();
  if (text.length > CUSTOM_INSTRUCTIONS_MAX) {
    throw new CustomInstructionsError("TOO_LONG", `Custom instructions can be at most ${CUSTOM_INSTRUCTIONS_MAX} characters.`);
  }
  const current = readOrThrow(abDir);
  if (text === current.text) return { saved: true, ...current };
  if (edit.revision !== current.revision) return { saved: false, ...current };
  atomicWriteFile(filePath(abDir), JSON.stringify({ version: 1, text } satisfies z.infer<typeof FileSchema>, null, 2), {
    fileMode: 0o600,
  });
  return { saved: true, ...withRevision(text) };
}

/** One request from the app, over loopback or from a phone. */
export function runCustomInstructionsRequest(abDir: string, raw: unknown) {
  const request = CustomInstructionsRequestSchema.parse(raw);
  return request.op === "get" ? readOrThrow(abDir) : saveCustomInstructions(abDir, request);
}

export function customInstructionsFailure(error: unknown): { code: string; message: string } {
  if (error instanceof CustomInstructionsError) return { code: error.code, message: error.message };
  if (error instanceof z.ZodError) return { code: "INVALID_ARGUMENT", message: "Invalid custom instructions request." };
  return { code: "UNAVAILABLE", message: "Custom instructions could not be saved on this machine." };
}
