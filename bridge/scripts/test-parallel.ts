// Runs the bridge suite as several `bun test --shard` processes at once. Most of
// the suite's time is spent waiting on PTYs, git and timers, so parts that wait
// side by side finish in about a third of the time of a single run.
import { createWriteStream, mkdirSync, readFileSync } from "node:fs";
import { availableParallelism } from "node:os";
import { join } from "node:path";
import { spawn, type ChildProcess } from "node:child_process";

// Beyond four, the longest single files decide the total, and terminal tests
// with real deadlines start to miss them on a loaded machine.
const PARTS = Math.max(1, Math.min(4, Math.floor(availableParallelism() / 2)));
const TAIL_LINES = 40;

const root = join(import.meta.dir, "..");
const logDir = join(root, ".tmp", "test-parallel");
mkdirSync(logDir, { recursive: true });

const children: ChildProcess[] = [];
for (const signal of ["SIGINT", "SIGTERM"] as const) {
  process.on(signal, () => {
    for (const child of children) child.kill();
    process.exit(1);
  });
}

function runPart(part: number): Promise<boolean> {
  const logPath = join(logDir, `part-${part}.log`);
  const log = createWriteStream(logPath);
  const child = spawn(process.execPath, ["test", `--shard=${part}/${PARTS}`], {
    cwd: root,
    stdio: ["ignore", "pipe", "pipe"],
  });
  children.push(child);
  child.stdout!.pipe(log, { end: false });
  child.stderr!.pipe(log, { end: false });
  return new Promise((resolve, reject) => {
    child.once("error", reject);
    // "close", not "exit": output can still be in the pipes at exit.
    child.once("close", (code) => {
      log.end(() => {
        report(part, code, logPath);
        resolve(code === 0);
      });
    });
  });
}

function report(part: number, code: number | null, logPath: string): void {
  const lines = readFileSync(logPath, "utf8").split(/\r?\n/);
  const summary = lines.findLast((line) => /^Ran \d+ tests? across /.test(line)) ?? "no summary: the run did not finish";
  console.log(`Part ${part}/${PARTS}: ${code === 0 ? "passed" : `FAILED (exit ${code})`}. ${summary}`);
  if (code === 0) return;
  const failed = [...new Set(lines.filter((line) => line.startsWith("(fail)")))];
  for (const line of failed.length > 0 ? failed : lines.slice(-TAIL_LINES)) console.log(`  ${line}`);
  console.log(`  Full output: ${logPath}`);
}

const started = Date.now();
console.log(`Running the bridge tests in ${PARTS} parts. Output goes to ${logDir}`);
const passed = await Promise.all(Array.from({ length: PARTS }, (_, i) => runPart(i + 1)));
console.log(`${passed.every(Boolean) ? "All parts passed" : "Some parts failed"} in ${Math.round((Date.now() - started) / 1000)} s.`);
process.exit(passed.every(Boolean) ? 0 : 1);
