//
//  fixedAvatar.ts
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

// Stable public IDs, shared with the shipped Swift asset/symbol allowlist.
export const fixedAvatarIDs = [
  "person.blue", "cat.orange", "dog.green", "bird.purple",
  "moon.indigo", "star.yellow", "leaf.teal", "mountain.gray",
] as const;

/** @param {unknown} value Stored or requested identifier
 * @return {string | undefined} Allowlisted avatar ID
 */
export function validAvatarID(value: unknown): string | undefined {
  return typeof value === "string" &&
    (fixedAvatarIDs as readonly string[]).includes(value) ? value : undefined;
}
