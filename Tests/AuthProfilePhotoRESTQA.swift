//
//  AuthProfilePhotoRESTQA.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Foundation

/// テスト専用CLI。本体のAuthProfilePhotoRESTをそのまま使い、loopbackだけに送信。
@main
struct AuthProfilePhotoRESTQA {
    static func main() async {
        do {
            let data = FileHandle.standardInput.readDataToEndOfFile()
            guard let payload = try JSONSerialization.jsonObject(with: data) as? [String: String],
                  let token = payload["idToken"], let uid = payload["uid"] else {
                throw AuthProfilePhotoREST.Failure()
            }
            let endpoint = URL(string: "http://127.0.0.1:19099/identitytoolkit.googleapis.com/v1/accounts:update")!
            try await AuthProfilePhotoREST.clearPhotoURL(idToken: token, apiKey: "fake-api-key",
                                                        uid: uid, bundleID: "local.qa",
                                                        endpoint: endpoint)
            print("PASS Swift REST helper server ACK")
        } catch {
            print("FAIL Swift REST helper")
            exit(1)
        }
    }
}
