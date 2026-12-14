import { describe, it, expect } from "bun:test";
import {
  displayPath, firstLine, unwrapShellDetailed, classifyShellCommand, shellDisplay, clipStrings,
  isReadOnlyScript,
} from "../src/structured/tool-display";
import { toolCall } from "../src/structured/tool-card";

describe("displayPath", () => {
  it("relativizes under cwd and collapses equal paths to a dot", () => {
    expect(displayPath("/p/src/a.ts", "/p", "/h")).toBe("src/a.ts");
    expect(displayPath("/p", "/p/", "/h")).toBe(".");
  });
  it("folds case for drive-letter bases and normalizes separators", () => {
    expect(displayPath("c:\\Users\\Me\\Proj\\src\\a.ts", "C:\\users\\me\\proj", "C:/h")).toBe("src/a.ts");
    expect(displayPath("C:\\Users\\Me\\Proj", "c:/users/me/proj", "C:/h")).toBe(".");
  });
  it("does not fold case for POSIX bases", () => {
    expect(displayPath("/P/a.ts", "/p", "/h")).toBe("/P/a.ts");
  });
  it("uses ~ under home and leaves outside paths alone", () => {
    expect(displayPath("/h/x/y.txt", "/p", "/h")).toBe("~/x/y.txt");
    expect(displayPath("/etc/hosts", "/p", "/h")).toBe("/etc/hosts");
  });
  it("strips the extended-length prefix", () => {
    expect(displayPath("\\\\?\\C:\\proj\\a.ts", "C:\\proj", "C:/h")).toBe("a.ts");
  });
  it("does not match a sibling that shares a prefix", () => {
    expect(displayPath("/proj2/a.ts", "/proj", "/h")).toBe("/proj2/a.ts");
  });
});

describe("firstLine", () => {
  it("takes the first non-blank line, collapses whitespace, marks more", () => {
    expect(firstLine("\n  a   b \nc")).toBe("a b …");
    expect(firstLine("single")).toBe("single");
    expect(firstLine("a\r\n\r\n  \n")).toBe("a");
    expect(firstLine("\r\na\r\nb")).toBe("a …");
    expect(firstLine(" \n \n")).toBe("");
  });
  it("clips with an ellipsis", () => {
    const out = firstLine("x".repeat(200), 10);
    expect(out).toHaveLength(10);
    expect(out.endsWith("…")).toBe(true);
  });
});

describe("unwrapShellDetailed", () => {
  const unwrapShell = (c: string) => unwrapShellDetailed(c).script;
  it("unwraps zsh double-quoted scripts", () => {
    expect(unwrapShell('/bin/zsh -lc "echo \\"hi\\" \\$x"')).toBe('echo "hi" $x');
  });
  it("unwraps bash single-quoted scripts", () => {
    expect(unwrapShell("bash -c 'echo '\\''hi'\\'''")).toBe("echo 'hi'");
  });
  it("unwraps PowerShell single-quoted scripts", () => {
    expect(unwrapShell("powershell.exe -NoProfile -Command 'Write-Output ''hi'''")).toBe("Write-Output 'hi'");
  });
  it("passes anything else through", () => {
    expect(unwrapShell("bun test")).toBe("bun test");
  });
});

describe("classifyShellCommand accepts", () => {
  const ok: Array<[string, object, { windows?: boolean }?]> = [
    ["Get-Content app/AGENTS.md", { action: "read", target: "app/AGENTS.md" }],
    ["Get-Content -Path a.ts -TotalCount 50", { action: "read", target: "a.ts" }],
    ["Get-Content a.ts | Select-Object -First 5", { action: "read", target: "a.ts" }],
    ['rg -n "foo(" src', { action: "search", target: "foo(", scope: "src" }],
    ["rg --files src", { action: "list", target: "src" }],
    ["Get-ChildItem src -Recurse", { action: "list", target: "src" }],
    ["sed -n '1,200p' a.ts", { action: "read", target: "a.ts" }],
    ["head -n 50 a.ts", { action: "read", target: "a.ts" }],
    ["cat -n a.ts", { action: "read", target: "a.ts" }],
    ["cat a.ts b.ts c.ts", { action: "read", target: "a.ts", more: 2 }],
    ["bat a.ts", { action: "read", target: "a.ts" }],
    ["ls", { action: "list", target: "." }],
    ["type a.txt", { action: "read", target: "a.txt" }, { windows: true }],
    ["grep -rn -e foo src | head -5", { action: "search", target: "foo", scope: "src" }],
  ];
  for (const [cmd, want, o] of ok) {
    it(cmd, () => expect(classifyShellCommand(cmd, o)).toEqual(want as never));
  }
});

describe("classifyShellCommand rejects", () => {
  const bad = [
    "git status",
    "rg --pre x foo",
    "rg --pre=x foo",
    "cat a > b",
    "cat a; rm b",
    "Get-ChildItem | ForEach-Object { rm $_ }",
    "cat a\nrm b",
    "cat a\r\nrm b",
    "find . -delete",
    "sed -i s/a/b/ f",
    'cat "$(rm x)"',
    "cat `rm x`",
    "cat a | sort -o b",
    "cat a | sort --output=b",
    "cat a | uniq - b",
    "tree -o out",
    "bat --pager=sh a",
    "type ls",
    "cat a || rm b",
    "cat a & rm b",
    "cat 'unterminated",
    "cat a | tee b",
    "cat a\\\" ; rm b\"",
    "cat",
  ];
  for (const cmd of bad) {
    it(JSON.stringify(cmd), () => expect(classifyShellCommand(cmd)).toBeUndefined());
  }
  it("keeps $ inside single quotes", () => {
    expect(classifyShellCommand("rg 'a$' src")).toEqual({ action: "search", target: "a$", scope: "src" });
  });
});

describe("shellDisplay", () => {
  it("relativizes classified paths but not a search query", () => {
    expect(shellDisplay("cat /p/a.ts", undefined, "/p")).toEqual({ action: "read", target: "a.ts" });
    expect(shellDisplay("rg /p/x /p/src", undefined, "/p")).toEqual({ action: "search", target: "/p/x", scope: "src" });
  });
  it("a classified exploration beats the description", () => {
    expect(shellDisplay("ls", "Remove files", "/p")).toEqual({ action: "list", target: "." });
  });
  it("a description becomes the summary of a run", () => {
    expect(shellDisplay("bun test", "Run the tests")).toEqual({ action: "run", target: "bun test", summary: "Run the tests" });
  });
  it("no description is a bare run", () => {
    expect(shellDisplay("bun test", "  ")).toEqual({ action: "run", target: "bun test" });
  });
  it("background is always a run", () => {
    expect(shellDisplay("ls", undefined, "/p", { background: true })).toEqual({ action: "run", target: "ls" });
  });
  it("unwraps the shell wrapper before classifying", () => {
    expect(shellDisplay("/bin/zsh -lc \"cat a.ts\"", undefined)).toEqual({ action: "read", target: "a.ts" });
  });
  it("PowerShell wrapper enables type", () => {
    expect(shellDisplay("powershell -Command 'type a.txt'", undefined)).toEqual({ action: "read", target: "a.txt" });
  });
  it("empty is undefined", () => {
    expect(shellDisplay("", "x")).toBeUndefined();
    expect(shellDisplay(undefined, undefined)).toBeUndefined();
  });
});

describe("shellDisplay refuses lookalike wrappers and write-capable flags", () => {
  const cases = [
    "bash -lc 'cat a' && rm -rf x && echo 'b'",
    "bash -c 'cat a' > /etc/x; echo 'y'",
    'bash -c "cat a" ; rm b ; echo "x"',
    "bash -c \"cat '$(rm x)'\"",
    "bash -c \"cat '`rm x`'\"",
    "powershell -Command 'gc a'; Remove-Item b; echo 'c'",
    "powershell.exe -Command 'Get-Content a'; Remove-Item -Recurse C:\\x; echo 'done'",
    "powershell -Command \"gc '$(rm x)'\"",
    "rg --hostname-bin=hb.cmd --hyperlink-format='file://{host}{path}' hello f.txt",
    "rg --hyperlink-format=x hello",
    "tree -R -L 1 -H .",
    "bat cache --clear",
    "find . -name '*.tmp' -delete",
    "find . -name x -exec rm {} +",
  ];
  for (const c of cases) {
    it(c, () => {
      const d = shellDisplay(c, undefined, undefined, {});
      expect(d?.action === "run" || d === undefined).toBe(true);
    });
  }
  it("takes --pre-glob's value as a flag argument", () => {
    expect(shellDisplay("rg --pre-glob '*.pdf' foo f.txt", undefined))
      .toEqual({ action: "search", target: "foo", scope: "f.txt" });
  });
});

describe("isReadOnlyScript", () => {
  const yes = ["cat a", "cd src && rg foo | head -n 5", "ls && cat a | sort", "find . -name x"];
  const no = [
    "rg -l foo | xargs rm", "cat a | tee b", "cat a | awk '{system(\"rm x\")}'", "cat a | sort -o b",
    "find . -delete", "ls && rm a", "cat a &", "cat a > b", "sed -i s/a/b/ f",
  ];
  for (const c of yes) it("accepts " + c, () => expect(isReadOnlyScript(c)).toBe(true));
  for (const c of no) it("rejects " + c, () => expect(isReadOnlyScript(c)).toBe(false));
});

describe("clipStrings", () => {
  it("marks truncated strings and deep-copies", () => {
    const src = { a: { b: "x".repeat(30) }, n: 1, l: ["short"] };
    const out = clipStrings(src, 10);
    expect(out.a.b).toBe("x".repeat(10) + "… [20 more chars]");
    expect(out.l).toEqual(["short"]);
    expect(out.n).toBe(1);
    expect(out.a).not.toBe(src.a);
    expect(src.a.b).toHaveLength(30);
  });
  it("replaces later strings with the marker once the budget is spent", () => {
    const out = clipStrings({ a: "x".repeat(10), b: "y".repeat(10), c: "zzz" }, 100, 15);
    expect(out.a).toBe("x".repeat(10));
    expect(out.b).toBe("y".repeat(10));
    expect(out.c).toBe("… [3 more chars]");
  });
});

describe("wiring", () => {
  it("toolCall carries display only when given", () => {
    expect(toolCall({ itemId: "a", toolKind: "shell" })).not.toHaveProperty("display");
    expect(toolCall({ itemId: "a", toolKind: "read", display: { action: "read", target: "x" } }).display)
      .toEqual({ action: "read", target: "x" });
  });
});
