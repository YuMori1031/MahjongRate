import {onCall, HttpsError} from "firebase-functions/v2/https";
import {getAuth} from "firebase-admin/auth";
import {requestIdentity} from "../cleanup/reviewBoundary";
import {ensureApp} from "../admin";
import {callableOptions} from "./options";
import {deleteUserDataAndAuth} from "../cleanup/deleteUserData";

/**
 * アプリ側から呼ぶ「退会」用 callable
 * - クライアントで再ログイン（requiresRecentLogin対策）してから呼ぶ想定
 * - ここでは「ログイン中ユーザー本人のみ」許可する
 */
export const deleteMyAccount = onCall(
  callableOptions,
  async (req) => {
    ensureApp();

    const {uid, qa} = requestIdentity(req, false);

    // クライアントの再認証に加え、サーバーでも直近の認証を要求する。
    const authTime = req.auth?.token.auth_time;
    if (typeof authTime !== "number" || !Number.isFinite(authTime) ||
        Date.now() / 1000 - authTime > 300 ||
        authTime > Date.now() / 1000 + 30) {
      throw new HttpsError("failed-precondition", "再認証してください。");
    }

    const confirm = (req.data?.confirm ?? "") as string;
    if (confirm !== "DELETE") {
      throw new HttpsError("invalid-argument", "confirm が不正です。");
    }

    // Fresh Auth claims must agree with the signed session before any
    // deletion. Ordinary unverified accounts can still remove themselves.
    const user = await getAuth().getUser(uid);
    const live = user.customClaims?.reviewQA;
    if (user.disabled || (qa ? live !== true ||
        !user.emailVerified || req.auth?.token.email_verified !== true :
      live !== undefined && live !== false)) {
      throw new HttpsError("permission-denied", "操作できません。");
    }
    await deleteUserDataAndAuth(uid, qa);

    return {ok: true};
  },
);
