// Checks that the R2 bucket honours conditional writes (If-Match /
// If-None-Match), which writeClipDraft's `ifMatch` relies on. Writes, reads
// and deletes one scratch object under experiments/_checks/; touches nothing else.
//
//   pnpm r2:conditional-check
import {
  deleteObject,
  getObjectWithEtag,
  PreconditionFailedError,
  putObject,
} from "@/lib/storage/r2";

const key = `experiments/_checks/conditional-write-${Date.now()}.json`;
const body = (n: number) => Buffer.from(JSON.stringify({ n }));

async function expectConflict(label: string, write: () => Promise<void>) {
  try {
    await write();
  } catch (error) {
    if (error instanceof PreconditionFailedError) {
      console.log(`ok   ${label}: refused`);
      return true;
    }
    throw error;
  }
  console.log(`FAIL ${label}: the write went through`);
  return false;
}

async function main() {
  let ok = true;
  try {
    await putObject(key, body(1), "application/json", { ifNoneMatch: "*" });
    console.log("ok   create with If-None-Match: * on a new key");
    ok = (await expectConflict("If-None-Match: * on an existing key", () =>
      putObject(key, body(99), "application/json", { ifNoneMatch: "*" })
    )) && ok;

    const first = await getObjectWithEtag(key);
    if (!first) throw new Error("scratch object vanished");
    await putObject(key, body(2), "application/json", { ifMatch: first.etag });
    console.log("ok   If-Match with the current ETag");

    ok = (await expectConflict("If-Match with a stale ETag", () =>
      putObject(key, body(3), "application/json", { ifMatch: first.etag })
    )) && ok;

    const last = await getObjectWithEtag(key);
    const n = last ? JSON.parse(last.body.toString("utf8")).n : null;
    if (n === 2) console.log("ok   stored value is the last allowed write");
    else {
      console.log(`FAIL stored value is ${n}, expected 2`);
      ok = false;
    }
    if ((await getObjectWithEtag(`${key}.missing`)) === null) {
      console.log("ok   missing key reads as null");
    } else {
      console.log("FAIL missing key did not read as null");
      ok = false;
    }
  } finally {
    await deleteObject(key).catch(() => {});
  }
  console.log(ok ? "\nR2 conditional writes work." : "\nR2 conditional writes are NOT reliable.");
  process.exit(ok ? 0 : 1);
}

main().catch((error) => {
  console.error(error);
  process.exit(1);
});
