//
//  options.ts
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import {type HttpsOptions} from "firebase-functions/v2/https";

// 既存のTEST Functionsと同じ実行リソースに明示的に制限する。
// 最大インスタンスは月額費用の上限ではないため、別途課金状況を確認する。
export const callableOptions: HttpsOptions = {
  region: "asia-northeast2",
  minInstances: 0,
  maxInstances: 1,
  memory: "256MiB",
  cpu: 1,
  concurrency: 80,
  timeoutSeconds: 60,
};
