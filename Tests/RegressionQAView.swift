//
//  RegressionQAView.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import SwiftUI
import Combine
import FirebaseAuth
import FirebaseFirestore

struct QACred: Codable { let email: String; let password: String }

@MainActor final class RegressionRunner: ObservableObject {
    @Published private(set) var report: [String] = []
    private let service = FirestoreStorage()
    private let vm = StorageViewModel.shared
    private let auth = AuthViewModel.shared
    private var creds: [QACred] = []
    private var didRun = false
    private var db: Firestore { Firestore.firestore() }

    private var reportURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("qa-report.txt")
    }
    private func note(_ text: String) {
        report.append(text)
        try? report.joined(separator: "\n").write(to: reportURL, atomically: true, encoding: .utf8)
    }
    private func check(_ value: Bool, _ label: String) {
        note((value ? "PASS " : "FAIL ") + label)
    }
    private func wait(_ label: String, _ condition: @escaping () async throws -> Bool) async throws {
        for _ in 0..<40 {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw NSError(domain: "QA timeout: "+label, code: 1)
    }
    private func signIn(_ index: Int) async throws -> String {
        if Auth.auth().currentUser != nil { try auth.signOut() }
        let c = creds[index]
        try await auth.signIn(email: c.email, password: c.password)
        try await wait("auth ready") { self.auth.sessionState == .ready && self.auth.user?.email == c.email }
        guard let current = Auth.auth().currentUser, current.isEmailVerified else { throw NSError(domain:"QA auth", code:1) }
        return current.uid
    }
    private func load(_ id: String) async throws -> GameRecord {
        try await db.collection("gameRecords").document(id).getDocument(source: .server).data(as: GameRecord.self)
    }
    private func findRecord(_ title: String) async throws -> GameRecord {
        let snap = try await db.collection("gameRecords").whereField("title", isEqualTo: title).getDocuments(source: .server)
        guard let first = snap.documents.first else { throw NSError(domain:"QA missing record", code:1) }
        return try first.data(as: GameRecord.self)
    }
    private func score(_ id: String, points: Int, resting: Bool = false, record: String, result: String, round: String) -> Score {
        Score(id:id, gameRecordID:record, gameResultID:result, gameRoundID:round, playerID:id, points:points, isResting:resting, updatedAt:nil)
    }
    func run() async {
        guard !didRun else { return }; didRun = true
        do {
            let url = Bundle.main.url(forResource:"qa-fixture", withExtension:"json")!
            creds = try JSONDecoder().decode([QACred].self, from: Data(contentsOf:url))
            if FileManager.default.fileExists(atPath: reportURL.path) {
                report = (try String(contentsOf: reportURL, encoding: .utf8)).split(separator:"\n").map(String.init)
                try await wait("restart auth restoration") { self.auth.sessionState == .ready && self.auth.user?.email == self.creds[0].email }
                let persistent = try await load("persisted-record")
                check(persistent.title == "Persisted title" && persistent.description == "Synthetic persistence", "再起動後の認証復元と保存済みレコード再読込")
                note("RESTART_DONE")
                return
            }
            let a = try await signIn(0)
            check(true, "メール認証済みユーザーA 本体AuthViewModelログイン")
            let code = try await service.generateUniqueInviteCode()
            check(code.count == 8, "招待コード生成")
            vm.addGameRecord(date:Date(), title:"QA initial", description:"before")
            try await wait("record creation") { try await self.db.collection("gameRecords").whereField("title",isEqualTo:"QA initial").getDocuments(source:.server).documents.count == 1 }
            let initial = try await findRecord("QA initial")
            guard let rid = initial.id, let invite = initial.inviteCode else { throw NSError(domain:"QA missing id",code:2) }
            check(initial.createdBy == a && initial.memberIDs == [a], "実ViewModelから対局記録作成・サーバー保存")
            try await GameRecordDetailView(record:initial).qaUpdate(title:"  QA edited  ", description:"  ")
            let edited = try await load(rid)
            check(edited.title == "QA edited" && edited.description == nil && edited.updatedAt != nil, "実画面編集メソッドでタイトル更新・説明削除・更新時刻")
            let oldDate = Date(timeIntervalSince1970:1735689600)
            try await service.addGameRecord(GameRecord(id:"persisted-record",date:oldDate,title:"Persisted title",description:"Synthetic persistence",createdBy:a,memberIDs:[a],inviteCode:code,updatedAt:nil))
            try await wait("persisted record") { (try? await self.load("persisted-record")) != nil }
            vm.startMyGameRecords()
            try await wait("record subscription") { self.vm.recordsState == .confirmed && self.vm.gameRecords.count == 2 }
            check(vm.groupedRecords.count == 2, "月別履歴グループ・更新月順")
            try await db.collection("gameRecords").document("malformed").setData(["memberIDs":[a],"createdBy":a])
            try await wait("malformed record") { self.vm.recordsState == .unreadable(1) }
            check(vm.gameRecords.count == 2, "破損レコードは通知し正常な記録の表示を維持")
            try await db.collection("gameRecords").document("malformed").delete()
            try await wait("malformed cleared") { self.vm.recordsState == .confirmed }
            try await db.disableNetwork()
            try await wait("cache state") { self.vm.recordsState == .cached }
            check(vm.gameRecords.count == 2, "ネットワーク障害時キャッシュ表示・未確認区別")
            try await db.enableNetwork()
            try await wait("resume") { self.vm.recordsState == .confirmed }
            vm.stopMyGameRecords()

            var pids: [String] = []
            for name in ["A","B","C","D"] {
                let player = try await service.addPlayer(to:rid,name:" "+name+" ")
                guard let id=player.id else { throw NSError(domain:"QA missing player",code:2) }
                pids.append(id)
            }
            try await service.updatePlayer(in:rid,playerID:pids[0],name:" A edited ")
            let p0 = try await db.collection("gameRecords").document(rid).collection("players").document(pids[0]).getDocument(source:.server).data(as:Player.self)
            check(p0.name == "A edited", "プレイヤー作成・編集の保存")
            let legacy = GameResult(id:"legacy",gameRecordID:rid,date:oldDate,title:"Legacy",rate:50,basePoints:25000,playerIDs:pids)
            try await service.addGameResult(legacy,to:rid)
            for (i,points) in [125,62].enumerated() {
                let round="legacy-\(i)"
                try await service.addGameRound(GameRound(id:round,gameRecordID:rid,gameResultID:"legacy",roundNumber:i+1))
                try await service.addScore(score(pids[0],points:points,record:rid,result:"legacy",round:round))
                for pid in pids.dropFirst() {
                    try await service.addScore(score(pid,points:0,resting:true,record:rid,result:"legacy",round:round))
                }
            }
            let legacyRef = db.collection("gameRecords").document(rid).collection("gameResults").document("legacy")
            try await legacyRef.collection("gameRounds").document("legacy-0").collection("scores").document(pids[0]).updateData(["updatedAt":FieldValue.delete()])
            check(legacy.balance(for:[score(pids[0],points:125,record:rid,result:"legacy",round:"x"),score(pids[0],points:62,record:rid,result:"legacy",round:"y")]) == -1550, "旧精算方式の125+62百点・負収支-1550")
            let rule = SettlementRule(returnPoints:30000,uma:[20,10,-10,-20])
            let result = GameResult(id:"bonus",gameRecordID:rid,date:Date(),title:"UmaOka",rate:50,basePoints:25000,settlementRule:rule,playerIDs:pids)
            try await service.addGameResult(result,to:rid)
            let scores=zip(pids,[300,300,250,150]).map { score($0.0,points:$0.1,record:rid,result:"bonus",round:"r1") }
            try await service.addGameRound(GameRound(id:"r1",gameRecordID:rid,gameResultID:"bonus",roundNumber:1))
            for s in scores { try await service.addScore(s) }
            let lines=result.settlement(scores)!
            check(lines[pids[0]]?.rank == 1 && lines[pids[1]]?.rank == 1 && lines[pids[2]]?.rank == 3, "同点順位 1,1,3,4")
            check(lines[pids[0]]?.balance == 1250 && lines[pids[1]]?.balance == 1250 && lines[pids[2]]?.balance == -750 && lines[pids[3]]?.balance == -1750, "ウマ・オカ同点分配と収支")
            check(lines.values.reduce(0){$0+$1.balance} == 0, "精算ゼロサム")
            check(result.settlement(Array(scores.dropLast())) == nil && result.settlement([scores[0],scores[0],scores[2],scores[3]]) == nil, "未入力・同一プレイヤー重複の精算除外")
            check(!SettlementRule(returnPoints:30000,uma:[20,10,-10,-19]).isValid, "合計不正ウマ拒否")
            check(SettlementDraft(base:25000,existing:SettlementRule(returnPoints:25000)).savedRule(base:25000) != nil, "既存の各戦精算設定維持")
            check(SettlementDraft(base:25000).savedRule(base:25000) == nil, "従来方式の既定を維持")
            try await service.addGameRound(GameRound(id:"bad",gameRecordID:rid,gameResultID:"bonus",roundNumber:2))
            try await service.addScore(score(pids[0],points:1,record:rid,result:"bonus",round:"bad"))
            let data = try await service.fetchPlayerStatistics(for:rid)
            let pA=data.players.first(where:{$0.id==pids[0]})!
            check(data.excluded == 1 && pA.total == -300 && pA.count == 3 && pA.history.count == 2, "Firestore実データの統計・旧形式時刻欠落・休み・不完全局除外")
            let loadedScores=try await service.fetchScores(for:rid,resultID:"bonus",roundID:"r1")
            check(loadedScores.count==4 && Set(loadedScores.map(\.points)) == Set([300,250,150]), "スコア4人分のサーバー再取得")
            try await service.addScore(score(pids[0],points:325,record:rid,result:"bonus",round:"r1"))
            try await service.addScore(score(pids[1],points:275,record:rid,result:"bonus",round:"r1"))
            let revisedScores=try await service.fetchScores(for:rid,resultID:"bonus",roundID:"r1")
            check(result.settlement(revisedScores)?[pids[0]]?.balance == 2125, "得点修正後の再計算・保存")
            check(try await service.hasScores(for:rid,playerID:pids[0]), "既存スコア有無のcollectionGroup照会")

            let b=try await signIn(1)
            try await vm.joinGameRecord(byInviteCode:invite)
            try await vm.joinGameRecord(byInviteCode:invite)
            let pending=try await db.collection("gameRecords").document(rid).collection("pendingMembers").getDocuments(source:.server)
            check(pending.documents.count==1 && pending.documents[0].documentID==b, "招待申請・重複申請の冪等性")
            check(!(try await service.fetchGameRecords()).contains(where:{$0.id==rid}), "承認前は参加記録一覧に出ない")
            _ = try await signIn(0)
            await GameRecordDetailView(record:try await load(rid)).qaApprove(try pending.documents[0].data(as:PendingMember.self))
            let approved=try await load(rid)
            let pendingAfter=try await db.collection("gameRecords").document(rid).collection("pendingMembers").getDocuments(source:.server)
            check(approved.memberIDs.contains(b) && pendingAfter.documents.isEmpty, "管理者の実画面承認トランザクション")
            _=try await signIn(1)
            check((try await service.fetchGameRecords()).contains(where:{$0.id==rid}), "承認後Bの記録一覧に表示")
            try await service.updatePlayer(in:rid,playerID:pids[0],name:"B edited")
            _=try await signIn(0)
            let editedByB=try await db.collection("gameRecords").document(rid).collection("players").document(pids[0]).getDocument(source:.server).data(as:Player.self)
            check(editedByB.name=="B edited", "別ユーザーによる編集をAが再取得")
            let stale=try await load(rid)
            let c=try await signIn(2)
            try await vm.joinGameRecord(byInviteCode:invite)
            _=try await signIn(0)
            let cp=try await db.collection("gameRecords").document(rid).collection("pendingMembers").document(c).getDocument(source:.server).data(as:PendingMember.self)
            await GameRecordDetailView(record:try await load(rid)).qaApprove(cp)
            check((try await load(rid)).memberIDs.contains(c), "C承認後メンバー3人")
            try await vm.qaLeave(stale)
            let afterLeave=try await load(rid)
            check(afterLeave.createdBy==b && !afterLeave.memberIDs.contains(a), "管理者退会でBへ引継ぎ")
            check(afterLeave.memberIDs.contains(c), "古い画面から退会しても直近承認Cを失わない")
            // Competing approval and owner departure must either preserve approved C,
            // or keep C pending for the new owner. Former owners cannot approve.
            let concurrent=GameRecord(id:"concurrent-record",date:Date(),title:"Concurrent",description:nil,createdBy:a,memberIDs:[a,b],inviteCode:"CONCUR88",updatedAt:nil)
            // A is now outside the original record but is still signed in.
            try await service.addGameRecord(concurrent)
            let conRef=db.collection("gameRecords").document("concurrent-record")
            try await conRef.collection("pendingMembers").document(c).setData(["memberID":c,"requestedAt":FieldValue.serverTimestamp()])
            let conPending=try await conRef.collection("pendingMembers").document(c).getDocument(source:.server).data(as:PendingMember.self)
            let conView=GameRecordDetailView(record:concurrent)
            async let approve: Void = conView.qaApprove(conPending)
            async let leave: Void = vm.qaLeave(concurrent)
            _ = try await (approve,leave)
            let conAfter=try await load("concurrent-record")
            let conStillPending=try await conRef.collection("pendingMembers").document(c).getDocument(source:.server).exists
            check(conAfter.createdBy==b && conAfter.memberIDs.contains(b) && !conAfter.memberIDs.contains(a) &&
                (conAfter.memberIDs.contains(c) != conStillPending), "同時承認・管理者退会でもCは参加済みまたは申請維持")
            _=try await signIn(1)
            let pendingRef=db.collection("gameRecords").document(rid).collection("pendingMembers").document(a)
            try await pendingRef.setData(["memberID":a,"requestedAt":FieldValue.serverTimestamp()])
            // Actual last-member deletion is separately tested using a single-member fixture, regardless of above race outcome.
            let sole=GameRecord(id:"sole-record",date:Date(),title:"Sole",description:nil,createdBy:b,memberIDs:[b],inviteCode:"SOLEQA88",updatedAt:nil)
            try await service.addGameRecord(sole)
            let soleRef=db.collection("gameRecords").document("sole-record")
            try await soleRef.collection("pendingMembers").document(c).setData(["memberID":c,"requestedAt":FieldValue.serverTimestamp()])
            try await service.addPlayer(to:"sole-record",name:"Sole player")
            try await vm.qaLeave(try await load("sole-record"))
            check(!(try await soleRef.getDocument(source:.server)).exists, "最終参加者退会で親記録削除")
            check((try await soleRef.collection("players").getDocuments(source:.server)).documents.isEmpty, "最終退会でプレイヤー削除")
            check((try await soleRef.collection("pendingMembers").getDocuments(source:.server)).documents.isEmpty, "最終退会で申請サブコレクションも削除")
            _=try await signIn(0)
            check((try await load("persisted-record")).title=="Persisted title", "他記録の既存データ保存")
            check(AuthViewModel.requiresSignOut(NSError(domain:AuthErrors.domain,code:AuthErrorCode.invalidUserToken.rawValue)), "無効トークン時ログアウト")
            check(!AuthViewModel.requiresSignOut(NSError(domain:AuthErrors.domain,code:AuthErrorCode.networkError.rawValue)), "通信失敗時セッションを維持")
            note("PHASE1_DONE")
        } catch {
            note("STOP \((error as NSError).domain) / \((error as NSError).code)")
        }
    }
}

struct RegressionQAView: View {
    @StateObject private var runner = RegressionRunner()
    var body: some View {
        NavigationStack {
            ScrollView { Text(runner.report.joined(separator:"\n")).font(.caption.monospaced()).frame(maxWidth:.infinity,alignment:.leading).padding() }
                .navigationTitle("ローカル回帰QA")
        }.task { await runner.run() }
    }
}
