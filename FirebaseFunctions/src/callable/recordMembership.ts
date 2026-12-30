//
//  recordMembership.ts
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import {onCall} from "firebase-functions/v2/https";
import {ensureApp} from "../admin";
import {callableOptions} from "./options";
import {
  documentID, leaveRecord, manageRecordMember,
} from "../cleanup/recordMembership";
import {requestReviewRecordIdentity} from "../cleanup/reviewBoundary";

export const leaveGameRecord = onCall(callableOptions, async (req) => {
  ensureApp();
  const {uid, qa} = requestReviewRecordIdentity(req);
  await leaveRecord(uid, documentID(req.data?.recordID), qa);
  return {ok: true};
});

export const approveGameRecordMember = onCall(callableOptions, async (req) => {
  ensureApp();
  const {uid, qa} = requestReviewRecordIdentity(req);
  await manageRecordMember(uid, documentID(req.data?.recordID),
    documentID(req.data?.targetUID), "approve", qa);
  return {ok: true};
});

export const rejectGameRecordMember = onCall(callableOptions, async (req) => {
  ensureApp();
  const {uid, qa} = requestReviewRecordIdentity(req);
  await manageRecordMember(uid, documentID(req.data?.recordID),
    documentID(req.data?.targetUID), "reject", qa);
  return {ok: true};
});

export const removeGameRecordMember = onCall(callableOptions, async (req) => {
  ensureApp();
  const {uid, qa} = requestReviewRecordIdentity(req);
  await manageRecordMember(uid, documentID(req.data?.recordID),
    documentID(req.data?.targetUID), "remove", qa);
  return {ok: true};
});
