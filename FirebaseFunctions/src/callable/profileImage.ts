//
//  profileImage.ts
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import {type getStorage} from "firebase-admin/storage";

// Callable base64 overhead is bounded. One image per authorized request.
export const maximumProfileImageBytes = 5 * 1024 * 1024;

type Bucket = ReturnType<ReturnType<typeof getStorage>["bucket"]>;
type ImageResult = {imageBase64: string; contentType: string};

/** Validate an explicit canonical path or extract it from a legacy URL.
 * Never download via that URL and never trust its token/query parameters.
 * @param {string} uid Authorized target UID
 * @param {string} bucket Configured storage bucket
 * @param {unknown} path Profile path
 * @param {unknown} url Legacy download URL
 * @return {string | undefined} Canonical object path
 */
export function canonicalProfilePath(uid: string, bucket: string,
  path: unknown, url: unknown): string | undefined {
  if (!uid || /[/\\]/.test(uid) || uid === "." || uid === "..") return;
  const matches = ["jpg", "jpeg", "png"].map((ext) =>
    `profileImages/${uid}.${ext}`);
  if (typeof path === "string" && matches.includes(path)) return path;
  if (typeof url !== "string") return;
  try {
    const parsed = new URL(url);
    let object: string | undefined;
    const prefix = `/v0/b/${bucket}/o/`;
    if (parsed.protocol === "https:" &&
        parsed.hostname === "firebasestorage.googleapis.com" &&
        parsed.pathname.startsWith(prefix)) {
      object = decodeURIComponent(parsed.pathname.slice(prefix.length));
    } else if (parsed.protocol === "gs:" && parsed.hostname === bucket) {
      object = decodeURIComponent(parsed.pathname.slice(1));
    }
    if (object && matches.includes(object)) return object;
  } catch {/* malformed legacy URL is not read */}
  return;
}

/** Only JPEG and PNG, verified by file header and metadata.
 * @param {Buffer} data Bytes
 * @return {string | undefined} MIME type
 */
function detectContentType(data: Buffer): string | undefined {
  if (data.length >= 8 && data.subarray(0, 8).equals(
    Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]))) return "image/png";
  if (data.length >= 4 && data[0] === 0xff && data[1] === 0xd8 &&
      data[2] === 0xff && data[data.length - 2] === 0xff &&
      data[data.length - 1] === 0xd9) return "image/jpeg";
  return;
}

/** Read a previously authorized, canonical path via the Admin Storage SDK.
 * Check metadata and pin the generation. Read bounded bytes, not a bearer URL.
 * @param {Bucket} bucket Configured bucket
 * @param {string} path Canonical path
 * @return {Promise<ImageResult | undefined>} Allowed encoded image
 */
export async function readProfileImage(bucket: Bucket, path: string):
  Promise<ImageResult | undefined> {
  try {
    const [metadata] = await bucket.file(path).getMetadata();
    const size = Number(metadata.size);
    if (!Number.isSafeInteger(size) || size <= 0 ||
        size > maximumProfileImageBytes || !metadata.generation) return;
    const file = bucket.file(path, {generation: String(metadata.generation)});
    const [data] = await file.download({start: 0, end: size - 1,
      validation: false});
    if (data.length !== size || data.length > maximumProfileImageBytes) return;
    const contentType = detectContentType(data);
    // Historic uploads omitted metadata (application/octet-stream). Accept a
    // verified header for those only, not an explicit incompatible MIME type.
    if (!contentType || (metadata.contentType &&
        metadata.contentType !== "application/octet-stream" &&
        metadata.contentType !== contentType)) return;
    if ((contentType === "image/png") !== path.endsWith(".png")) return;
    // Ensure the object's live version still matches what we read.
    const [latest] = await bucket.file(path).getMetadata();
    if (String(latest.generation) !== String(metadata.generation)) return;
    return {imageBase64: data.toString("base64"), contentType};
  } catch (error) {
    const code = (error as {code?: number | string}).code ?? 0;
    if ([404, 412, "404", "412"].includes(code)) return;
    throw error;
  }
}
