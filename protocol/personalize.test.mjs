// Checks that a personalized package is still one Android will install.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { homedir, tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { personalize } from "../docs/app/personalize.js";

const apk = new URL("../android/app/build/outputs/apk/release/app-release.apk", import.meta.url);
const tools = join(process.env.ANDROID_HOME ?? join(homedir(), "Library/Android/sdk"), "build-tools");
const apksigner = join(tools, readdirSync(tools).sort().at(-1), "apksigner");

test("the signature survives, however often it's done and however long the text is", () => {
  const folder = mkdtempSync(join(tmpdir(), "shoooot-"));
  try {
    let bytes = readFileSync(apk);
    for (const text of ["v=1&k=abc", "v=1&n=" + "é".repeat(3000), ""]) {
      bytes = personalize(bytes, text);
      const file = join(folder, "app.apk");
      writeFileSync(file, bytes);
      execFileSync(apksigner, ["verify", file]);
      if (text) assert.ok(Buffer.from(bytes).includes(text));
    }
    assert.ok(!Buffer.from(bytes).includes("v=1&k=abc"), "earlier details are replaced");
  } finally {
    rmSync(folder, { recursive: true });
  }
});

test("other files are refused", () => {
  assert.throws(() => personalize(new Uint8Array(100), "x"));
});
