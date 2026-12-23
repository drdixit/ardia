import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

import { OfflineError, patchedUblock } from "../../../scripts/lib/ublock-pinned.mjs";

const UBO_SCRIPT = new URL("../../../crates/ardia-app/resources/ubo.sh", import.meta.url);
const COMPILE_LISTS = fileURLToPath(new URL("./ubo-compile-lists.mjs", import.meta.url));
const RECORDED = { compiledMagic: 174, digest: "fa94b11ef68e5686936365bd5b193517ca017179aaa456100faee8b5db5a1b8c" };

test("the packaged lists compile to the output recorded for compiledMagic, so an update can keep compiled lists", async (t) => {
  let built;
  try {
    built = await patchedUblock(UBO_SCRIPT);
  } catch (error) {
    if (error instanceof OfflineError) return t.skip(error.message);
    throw error;
  }
  try {
    const output = execFileSync(process.execPath, ["--no-warnings", COMPILE_LISTS, built.ext.href], { encoding: "utf8" });
    const { lists, ...compiled } = JSON.parse(output);
    for (const key of ["ublock-filters", "easylist", "easyprivacy", "urlhaus-1"]) assert.ok(lists.includes(key), `${key} is compiled`);
    if (compiled.compiledMagic === RECORDED.compiledMagic) {
      assert.equal(
        compiled.digest,
        RECORDED.digest,
        `the packaged lists compile differently, but compiledMagic is still ${RECORDED.compiledMagic}, so existing profiles would keep their old compiled lists. Raise compiledMagic in packages/ardiacore/scripts/ubo.sh and crates/ardia-app/resources/ubo.sh, run this test again, and record here the compiledMagic and digest it reports`,
      );
    }
    assert.deepEqual(compiled, RECORDED, `compiledMagic changed: record compiledMagic ${compiled.compiledMagic} and digest ${compiled.digest} here`);
  } finally {
    built.remove();
  }
});
