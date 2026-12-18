import "server-only";
import {
  DeleteObjectCommand,
  GetObjectCommand,
  HeadObjectCommand,
  ListObjectsV2Command,
  PutObjectCommand,
  S3Client,
} from "@aws-sdk/client-s3";
import { getSignedUrl } from "@aws-sdk/s3-request-presigner";

function requiredEnv(name: string): string {
  const value = process.env[name];
  if (!value) {
    throw new Error(`${name} is not set`);
  }
  return value;
}

let client: S3Client | undefined;

function getClient(): S3Client {
  if (client) return client;
  client = new S3Client({
    region: "auto",
    endpoint: requiredEnv("R2_ENDPOINT"),
    credentials: {
      accessKeyId: requiredEnv("R2_ACCESS_KEY_ID"),
      secretAccessKey: requiredEnv("R2_SECRET_ACCESS_KEY"),
    },
  });
  return client;
}

function getBucket(): string {
  return requiredEnv("R2_BUCKET_NAME");
}

/** A conditional write lost: the object changed (or appeared) since it was read. */
export class PreconditionFailedError extends Error {
  constructor(readonly key: string) {
    super(`${key} changed since it was read`);
    this.name = "PreconditionFailedError";
  }
}

function httpStatus(error: unknown): number | undefined {
  return (error as { $metadata?: { httpStatusCode?: number } }).$metadata?.httpStatusCode;
}

/**
 * Writes the object. With `ifMatch` (an ETag from
 * getObjectWithEtag) the write only happens if the object is unchanged; with
 * `ifNoneMatch: "*"` only if it doesn't exist yet. Otherwise it throws
 * PreconditionFailedError (412, or 409 when another conditional write to the
 * same key was in flight).
 */
export async function putObject(
  key: string,
  body: Buffer | Uint8Array,
  contentType: string,
  conditions: { ifMatch?: string; ifNoneMatch?: "*" } = {}
): Promise<void> {
  try {
    await getClient().send(
      new PutObjectCommand({
        Bucket: getBucket(),
        Key: key,
        Body: body,
        ContentType: contentType,
        ...(conditions.ifMatch ? { IfMatch: conditions.ifMatch } : {}),
        ...(conditions.ifNoneMatch ? { IfNoneMatch: conditions.ifNoneMatch } : {}),
      })
    );
  } catch (error) {
    const conditional = Boolean(conditions.ifMatch || conditions.ifNoneMatch);
    const status = httpStatus(error);
    if (conditional && (status === 412 || status === 409)) {
      throw new PreconditionFailedError(key);
    }
    throw error;
  }
}

/** The object and its ETag (for a later conditional putObject), or null on 404. */
export async function getObjectWithEtag(
  key: string
): Promise<{ body: Buffer; etag: string } | null> {
  let result;
  try {
    result = await getClient().send(new GetObjectCommand({ Bucket: getBucket(), Key: key }));
  } catch (error) {
    const status = httpStatus(error);
    const name = (error as { name?: string }).name;
    if (status === 404 || name === "NoSuchKey") return null;
    throw error;
  }
  const bytes = await result.Body?.transformToByteArray();
  if (!bytes || !result.ETag) {
    throw new Error(`Object read without body or ETag: ${key}`);
  }
  return { body: Buffer.from(bytes), etag: result.ETag };
}

export async function getObject(key: string): Promise<Buffer> {
  const result = await getClient().send(
    new GetObjectCommand({ Bucket: getBucket(), Key: key })
  );
  const bytes = await result.Body?.transformToByteArray();
  if (!bytes) {
    throw new Error(`Object not found: ${key}`);
  }
  return Buffer.from(bytes);
}

/** True when the key exists; false on 404. Other errors propagate. */
export async function objectExists(key: string): Promise<boolean> {
  try {
    await getClient().send(new HeadObjectCommand({ Bucket: getBucket(), Key: key }));
    return true;
  } catch (error) {
    const status = (error as { $metadata?: { httpStatusCode?: number } }).$metadata
      ?.httpStatusCode;
    if (status === 404) return false;
    throw error;
  }
}

export async function deleteObject(key: string): Promise<void> {
  await getClient().send(
    new DeleteObjectCommand({ Bucket: getBucket(), Key: key })
  );
}

export async function getSignedDownloadUrl(
  key: string,
  expiresInSeconds = 3600
): Promise<string> {
  const command = new GetObjectCommand({ Bucket: getBucket(), Key: key });
  return getSignedUrl(getClient(), command, { expiresIn: expiresInSeconds });
}

/** Signed PUT for one key. The uploader must send the same Content-Type. */
export async function getSignedUploadUrl(
  key: string,
  contentType: string,
  expiresInSeconds = 900
): Promise<string> {
  const command = new PutObjectCommand({
    Bucket: getBucket(),
    Key: key,
    ContentType: contentType,
  });
  return getSignedUrl(getClient(), command, { expiresIn: expiresInSeconds });
}

/** Immediate "subfolders" under `prefix` (which should end in "/"). */
export async function listChildPrefixes(prefix: string): Promise<string[]> {
  const prefixes: string[] = [];
  let token: string | undefined;
  do {
    const result = await getClient().send(
      new ListObjectsV2Command({
        Bucket: getBucket(),
        Prefix: prefix,
        Delimiter: "/",
        ContinuationToken: token,
      })
    );
    for (const entry of result.CommonPrefixes ?? []) {
      if (entry.Prefix) prefixes.push(entry.Prefix);
    }
    token = result.IsTruncated ? result.NextContinuationToken : undefined;
  } while (token);
  return prefixes;
}
