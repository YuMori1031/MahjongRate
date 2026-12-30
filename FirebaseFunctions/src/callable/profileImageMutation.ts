//
//  profileImageMutation.ts
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import {getAuth} from "firebase-admin/auth";
import {getStorage} from "firebase-admin/storage";
import {FieldValue} from "firebase-admin/firestore";
import {HttpsError} from "firebase-functions/v2/https";
import {ensureApp} from "../admin";
import {withProfileImageLease} from "../cleanup/profileImageLease";
import {maximumProfileImageBytes} from "./profileImage";
import {validAvatarID} from "./fixedAvatar";

/** Strict base64 and bounded JPEG; no client path or URL is accepted.
 * @param {unknown} value input
 * @return {Buffer} JPEG bytes
 */
function decodeJPEG(value: unknown): Buffer {
  if (typeof value !== "string" || !value.length ||
      value.length > Math.ceil(maximumProfileImageBytes / 3) * 4 ||
      !/^[A-Za-z0-9+/]+={0,2}$/.test(value)) {
    throw new HttpsError("invalid-argument", "画像データが不正です。");
  }
  const data = Buffer.from(value, "base64");
  if (data.toString("base64") !== value || data.length < 4 ||
      data.length > maximumProfileImageBytes || data[0] !== 0xff ||
      data[1] !== 0xd8 || data[2] !== 0xff ||
      data[data.length - 2] !== 0xff || data[data.length - 1] !== 0xd9) {
    throw new HttpsError("invalid-argument", "JPEG画像が不正です。");
  }
  return data;
}

/** Mutate only the authenticated caller's canonical profile image.
 * @param {string} uid validated authenticated UID
 * @param {unknown} input callable data
 * @return {Promise<object>} result
 */
export async function mutateOwnProfileImage(uid: string,
  input: unknown): Promise<object> {
  if (!input || typeof input !== "object") {
    throw new HttpsError("invalid-argument", "画像の操作が不正です。");
  }
  const request = input as Record<string, unknown>;
  const update = request.operation === "updateOwnImage";
  const setAvatar = request.operation === "setOwnAvatar";
  const clearAvatar = request.operation === "clearOwnAvatar";
  if ((!update && !setAvatar && !clearAvatar &&
      request.operation !== "deleteOwnImage") ||
      Object.keys(request).some((key) => key !== "operation" &&
        !(update && key === "imageBase64") &&
        !(setAvatar && key === "avatarID"))) {
    throw new HttpsError("invalid-argument", "画像の操作が不正です。");
  }
  const avatarID = setAvatar ? validAvatarID(request.avatarID) : undefined;
  if (setAvatar && !avatarID) {
    throw new HttpsError("invalid-argument", "アバターが不正です。");
  }
  const data = update ? decodeJPEG(request.imageBase64) : undefined;
  const app = ensureApp();
  const auth = getAuth(app);
  return withProfileImageLease(uid, async (assertLease, updateMember) => {
    const user = await auth.getUser(uid);
    if (!user.emailVerified || user.customClaims?.reviewQA === true) {
      throw new HttpsError("permission-denied", "操作できません。");
    }
    await assertLease();
    // Avatar changes are metadata-only. Leave all previous image objects,
    // legacy URL fields and Auth.photoURL unchanged for a reversible switch.
    if (avatarID) {
      await updateMember({avatarID});
      return {ok: true, avatarID};
    }
    if (clearAvatar) {
      await updateMember({avatarID: FieldValue.delete()});
      return {ok: true};
    }
    const bucket = getStorage(app).bucket();
    const path = `profileImages/${uid}.jpg`;
    if (data) {
      const file = bucket.file(path);
      let generation: number | string = 0;
      try {
        const [metadata] = await file.getMetadata();
        if (!metadata.generation) throw Error("Missing generation");
        generation = String(metadata.generation);
      } catch (e) {
        if ((e as {code?: number}).code !== 404) throw e;
      }
      await assertLease();
      // One bounded upload, precondition prevents concurrent overwrite.
      // GCS/Admin SDK never requests a Firebase download token. A replacement
      // intentionally removes the caller's previous token metadata.
      await file.save(data, {resumable: false,
        preconditionOpts: {ifGenerationMatch: generation},
        metadata: {contentType: "image/jpeg", cacheControl: "private, no-store",
          metadata: {}}});
      const [stored] = await file.getMetadata();
      if (stored.metadata?.firebaseStorageDownloadTokens ||
          !stored.generation || Number(stored.size) !== data.length ||
          stored.contentType !== "image/jpeg") {
        throw new HttpsError("internal", "画像の保存を確認できませんでした。");
      }
      // Old suffix objects/tokens aren't silently revoked. They remain a
      // separate explicit migration concern until the user deletes them.
      await assertLease();
      // Canonical path immediately enables new SDK read even if Auth update
      // fails. The same caller can safely retry the same object.
      await updateMember({iconPath: path, iconURL: FieldValue.delete(),
        avatarID: FieldValue.delete()});
      await auth.updateUser(uid, {photoURL: null});
      const verified = await auth.getUser(uid);
      const [latest] = await file.getMetadata();
      if (verified.photoURL || latest.generation !== stored.generation ||
          latest.metadata?.firebaseStorageDownloadTokens) {
        throw new HttpsError("aborted", "画像の更新を再確認してください。");
      }
      await assertLease();
      return {ok: true, iconPath: path};
    }
    // Only the caller's three historical canonical extensions are removed.
    // If an operation fails midway, the same request safely retries. Metadata
    // stays until all object removals succeed; the account lease is released.
    for (const suffix of ["jpg", "jpeg", "png"]) {
      await assertLease();
      const file = bucket.file(`profileImages/${uid}.${suffix}`);
      await file.delete({ignoreNotFound: true});
    }
    await auth.updateUser(uid, {photoURL: null});
    const verified = await auth.getUser(uid);
    if (verified.photoURL) {
      throw new HttpsError("aborted", "画像の削除を再確認してください。");
    }
    await updateMember({iconPath: FieldValue.delete(),
      iconURL: FieldValue.delete(), avatarID: FieldValue.delete()});
    return {ok: true};
  });
}
