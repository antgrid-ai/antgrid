import { describe, it, expect } from "bun:test";
import {
  flattenForSubmit,
  padBareVerb,
  PASTE_END,
  PASTE_START,
  PtySubmitQueue,
  SUBMIT_CR_GAP_MS,
  submitPlan,
} from "../src/pty-submit";

const tick = () => new Promise<void>((r) => setTimeout(r, 0));

/** A gap the test opens and closes by hand, so the window between a line and
 *  its CR is observable rather than raced. */
function gate() {
  const asked: number[] = [];
  let pending: (() => void) | null = null;
  return {
    asked,
    sleep(ms: number) {
      asked.push(ms);
      return new Promise<void>((resolve) => {
        pending = resolve;
      });
    },
    /** Runs the queue to a standstill, releasing each gap as it opens. */
    async drain(): Promise<void> {
      for (let i = 0; i < 8; i++) {
        await tick();
        if (!pending) continue;
        const resolve = pending;
        pending = null;
        resolve();
      }
      await tick();
    },
  };
}

describe("PtySubmitQueue", () => {
  it("writes through synchronously while idle", () => {
    const writes: string[] = [];
    const q = new PtySubmitQueue({ write: (d) => writes.push(d) });
    q.write("a");
    // Asserted before any await: the keystroke hot path must not grow a
    // scheduling hop.
    expect(writes).toEqual(["a"]);
  });

  it("holds the CR back until the gap has elapsed", async () => {
    const writes: string[] = [];
    const g = gate();
    const q = new PtySubmitQueue({ write: (d) => writes.push(d), sleep: g.sleep });
    q.submit("hello");
    await Promise.resolve();
    expect(writes).toEqual(["hello"]);
    expect(g.asked).toEqual([SUBMIT_CR_GAP_MS]);
    await g.drain();
    expect(writes).toEqual(["hello", "\r"]);
  });

  it("orders a keystroke arriving mid-submit after the CR", async () => {
    const writes: string[] = [];
    const g = gate();
    const q = new PtySubmitQueue({ write: (d) => writes.push(d), sleep: g.sleep });
    q.submit("hello");
    await Promise.resolve();
    // Written through, the key would land INSIDE the injected line.
    q.write("x");
    expect(writes).toEqual(["hello"]);
    await g.drain();
    expect(writes).toEqual(["hello", "\r", "x"]);
  });

  it("does not interleave two submits", async () => {
    const writes: string[] = [];
    const g = gate();
    const q = new PtySubmitQueue({ write: (d) => writes.push(d), sleep: g.sleep });
    q.submit("a");
    q.submit("b");
    await g.drain();
    expect(writes).toEqual(["a", "\r", "b", "\r"]);
  });

  it("keeps accepting writes after the raw writer throws", async () => {
    const writes: string[] = [];
    const g = gate();
    let dead = true;
    const q = new PtySubmitQueue({
      write: (d) => {
        if (dead) throw new Error("PTY gone");
        writes.push(d);
      },
      sleep: g.sleep,
    });
    q.submit("doomed");
    await g.drain();
    dead = false;
    // Synchronous again: a tail left rejected would swallow every later write.
    q.write("later");
    expect(writes).toEqual(["later"]);
  });
});

describe("padBareVerb", () => {
  it("pads a bare verb so Enter submits it literally", () => {
    expect(padBareVerb("/compact")).toBe("/compact ");
  });

  it("leaves anything that already clears the suggestion list alone", () => {
    expect(padBareVerb("/code-review --fix")).toBe("/code-review --fix");
    expect(padBareVerb("/review /etc/passwd")).toBe("/review /etc/passwd");
    expect(padBareVerb("ship it")).toBe("ship it");
    expect(padBareVerb("")).toBe("");
    expect(padBareVerb("x".repeat(400))).toBe("x".repeat(400));
  });
});

describe("PtySubmitQueue: the gap after the CR", () => {
  // The guest tokenizes a read as a whole in BOTH directions, so a write landing
  // in the CR's read robs it of its own key event exactly as a CR sharing the
  // line's read does — and the queue handing control back the instant the CR is
  // written is what lets the next write do that.
  it("holds a following write back until the CR's own read has closed", async () => {
    const writes: string[] = [];
    const g = gate();
    const q = new PtySubmitQueue({ write: (d) => writes.push(d), sleep: g.sleep });
    q.submit("hello");
    await g.drain();
    expect(writes).toEqual(["hello", "\r"]);
    // Two gaps, not one: before the CR and after it.
    expect(g.asked).toEqual([SUBMIT_CR_GAP_MS, SUBMIT_CR_GAP_MS]);
  });

  it("still returns to the synchronous fast path once the trailing gap closes", async () => {
    const writes: string[] = [];
    const g = gate();
    const q = new PtySubmitQueue({ write: (d) => writes.push(d), sleep: g.sleep });
    q.submit("hello");
    await g.drain();
    q.write("x");
    // Asserted before any await: the keystroke path must not keep a scheduling
    // hop it inherited from a finished submit.
    expect(writes).toEqual(["hello", "\r", "x"]);
  });
});

describe("PtySubmitQueue: an agent's own CR gap", () => {
  // Codex on Windows reads a line typed in one burst as a paste and swallows an
  // Enter that follows within ~150 ms; only the wait BEFORE the CR is about that.
  it("replaces the default before the CR and nowhere else", async () => {
    const writes: string[] = [];
    const g = gate();
    const q = new PtySubmitQueue({ write: (d) => writes.push(d), sleep: g.sleep, crGapMs: 250 });
    q.submit("hello");
    await g.drain();
    q.submitPaste("a\nb");
    await g.drain();
    expect(g.asked).toEqual([250, SUBMIT_CR_GAP_MS, 250, SUBMIT_CR_GAP_MS]);
  });
});

describe("padBareVerb: what is not a verb", () => {
  // `\S+` accepts every non-space run, so a path the user typed as a bare line
  // came back with a space appended to it.
  it("leaves a bare path alone", () => {
    expect(padBareVerb("/etc/hosts")).toBe("/etc/hosts");
    expect(padBareVerb("/usr/local/bin/foo")).toBe("/usr/local/bin/foo");
    expect(padBareVerb("/c/Users\Admin")).toBe("/c/Users\Admin");
  });

  it("still pads a verb that only looks like one segment", () => {
    expect(padBareVerb("/clear")).toBe("/clear ");
    expect(padBareVerb("/code-review")).toBe("/code-review ");
    expect(padBareVerb("/plugin:skill")).toBe("/plugin:skill ");
  });
});

describe("submitting a multi-line block", () => {
  it("puts the whole block and both delimiters in ONE write, with the CR still on its own", async () => {
    const writes: string[] = [];
    const g = gate();
    const q = new PtySubmitQueue({ write: (d) => writes.push(d), sleep: g.sleep });
    q.submitPaste("first\nsecond\nthird");
    await g.drain();
    // A guest that saw an unterminated paste would read the rest of the block as
    // keystrokes and submit once per newline, which is the whole defect.
    expect(writes).toEqual([`${PASTE_START}first\nsecond\nthird${PASTE_END}`, "\r"]);
  });

  it("strips the control characters that would close the paste early", async () => {
    const writes: string[] = [];
    const g = gate();
    const q = new PtySubmitQueue({ write: (d) => writes.push(d), sleep: g.sleep });
    q.submitPaste(`a${PASTE_END}b\r\nc\x03`);
    await g.drain();
    // Removed rather than escaped: an ESC left in the body ends the paste and
    // hands the remainder back to the keystroke path.
    expect(writes[0]).toBe(`${PASTE_START}a[201~b\nc${PASTE_END}`);
  });
});

describe("submitPlan", () => {
  it("leaves an ordinary single line exactly as typed, either way", () => {
    expect(submitPlan("/compact", false)).toEqual({ paste: false, text: "/compact" });
    expect(submitPlan("/compact", true)).toEqual({ paste: false, text: "/compact" });
  });

  it("pastes a block only when the guest announced the mode", () => {
    expect(submitPlan("one\ntwo", true)).toEqual({ paste: true, text: "one\ntwo" });
  });

  it("flattens a block for a guest that never announced it, rather than typing escapes at it", () => {
    expect(submitPlan("one\ntwo", false)).toEqual({ paste: false, text: "one two" });
  });
});

describe("flattenForSubmit", () => {
  it("collapses every run of whitespace, so one block becomes one submit", () => {
    expect(flattenForSubmit("first\n\n  second\tthird \n")).toBe("first second third");
  });

  it("drops control characters instead of typing them into the composer", () => {
    expect(flattenForSubmit("a\x1b[Ab\x03c")).toBe("a[Abc");
  });
});
