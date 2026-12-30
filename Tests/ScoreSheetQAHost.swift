//
//  ScoreSheetQAHost.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import SwiftUI
import FirebaseFirestore
import FirebaseAuth

@MainActor enum ScoreQAProbe {
    static var mode=0
    static var firstDone=false
    static var done=false
    static var beforeEnabled=false
    static var beforePoints:[Int]=[]
    static var saved=false
    static var retryRequested=false
    static var retryEnabled=false
    static var retryPoints:[Int]=[]
    static var subscribedPoints:[Int]=[]
    static func reset(_ m:Int) {
        mode=m; firstDone=false; done=false; beforeEnabled=false; beforePoints=[]; saved=false; retryRequested=false; retryEnabled=false; retryPoints=[]
    }
}
struct ScoreSheetQAHost: View {
    @State private var presented = false
    @State private var status = ""
    @State private var didRun = false
    @State private var mode=0
    private let ids=["score-p1","score-p2","score-p3","score-p4"]
    private var result:GameResult {GameResult(id:"score-session",gameRecordID:"score-guard-record",date:Date(),title:"Fixture",rate:50,basePoints:25000,playerIDs:ids)}
    private var round:GameRound? {
        mode==2 ? nil : GameRound(id:mode==0 ? "score-existing":"score-bad",gameRecordID:"score-guard-record",gameResultID:"score-session",roundNumber:mode+1)
    }
    private var reportURL:URL {FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0].appendingPathComponent("score-fixed-qa.txt")}
    private func note(_ ok:Bool,_ message:String) {
        status += (ok ? "PASS ":"FAIL ")+message+"\n"
        try? status.write(to:reportURL,atomically:true,encoding:.utf8)
    }
    private func wait(_ condition:@escaping ()->Bool) async throws {
        for _ in 0..<100 { if condition(){return}; try await Task.sleep(for:.milliseconds(200)) }
        throw NSError(domain:"Score QA timeout",code:1)
    }
    private func points(_ rid:String) async throws -> [Int] {
        let rows=try await Firestore.firestore().collection("gameRecords").document("score-guard-record").collection("gameResults").document("score-session").collection("gameRounds").document(rid).collection("scores").getDocuments(source:.server).documents
        return try rows.sorted{$0.documentID<$1.documentID}.map{ doc in
            guard let p=doc.data()["points"] as? Int else {throw NSError(domain:"QA raw points",code:1)}
            return p
        }
    }
    var body:some View {
        ScrollView {Text(status).font(.caption.monospaced()).padding()}
            .sheet(isPresented:$presented){
                ScoreSheetView(recordID:"score-guard-record",result:result,players:ids.map{Player(id:$0,name:$0)},round:round,nextRoundNumber:3,onSaved:{ScoreQAProbe.saved=true})
            }
            .task {
                guard !didRun else{return};didRun=true
                do {
                    try await wait {AuthViewModel.shared.user?.email=="regression-a@example.invalid" && AuthViewModel.shared.sessionState == .ready}
                    let db=Firestore.firestore()
                    mode=0; ScoreQAProbe.reset(0)
                    try await db.disableNetwork()
                    presented=true
                    try await wait{ScoreQAProbe.firstDone}
                    note(!ScoreQAProbe.beforeEnabled && !ScoreQAProbe.saved,"既存局オフライン初期読込後、UIと直接保存を両方拒否")
                    try await db.enableNetwork()
                    try await db.waitForPendingWrites()
                    note(try await points("score-existing")==[350,300,200,150],"再接続後も元の得点を保持")
                    let legacyScores=try await FirestoreStorage().fetchScores(for:"score-guard-record",resultID:"score-session",roundID:"score-existing")
                    note(legacyScores.sorted{$0.playerID<$1.playerID}.map(\.points)==[350,300,200,150],"旧updatedAt欠落を通常fetchScoresで4件取得")
                    let listener=FirestoreStorage().subscribeScores(for:"score-guard-record",resultID:"score-session",roundID:"score-existing") { values in
                        Task { @MainActor in ScoreQAProbe.subscribedPoints=values.sorted{$0.playerID<$1.playerID}.map(\.points) }
                    }
                    try await wait{ScoreQAProbe.subscribedPoints.count==4}
                    listener.remove()
                    note(ScoreQAProbe.subscribedPoints==[350,300,200,150],"旧形式をsubscribeScoresでも4件取得")
                    ScoreQAProbe.retryRequested=true
                    try await wait{ScoreQAProbe.done}
                    note(ScoreQAProbe.retryEnabled && ScoreQAProbe.retryPoints==[350,300,200,150],"再読込で旧時刻欠落を含む全員の保存値復元")
                    try await db.waitForPendingWrites()
                    let revised=try await points("score-existing")
                    note(ScoreQAProbe.saved && revised==[375,275,200,150],"既存局再読込後の正常な編集保存")
                    presented=false
                    try await Task.sleep(for:.seconds(2))

                    mode=1;ScoreQAProbe.reset(1);presented=true
                    try await wait{ScoreQAProbe.done}
                    note(!ScoreQAProbe.beforeEnabled && !ScoreQAProbe.saved,"変換失敗を含む既存局は保存不可")
                    let malformed=try await db.collection("gameRecords").document("score-guard-record").collection("gameResults").document("score-session").collection("gameRounds").document("score-bad").collection("scores").document("score-p1").getDocument(source:.server)
                    note(malformed.data()?["points"] as? String=="malformed","破損データも0で上書きしない")
                    do {
                        _ = try await FirestoreStorage().fetchScores(for:"score-guard-record",resultID:"score-session",roundID:"score-bad")
                        note(false,"通常取得で壊れた必須点数を検出")
                    } catch { note(true,"通常取得で壊れた必須点数を検出") }
                    presented=false
                    try await Task.sleep(for:.seconds(2))

                    mode=2;ScoreQAProbe.reset(2);presented=true
                    try await wait{ScoreQAProbe.done}
                    try await db.waitForPendingWrites()
                    let rounds=try await FirestoreStorage().fetchGameRounds(for:"score-guard-record",resultID:"score-session")
                    let added=rounds.first(where:{$0.roundNumber==3})
                    var newPoints:[Int]=[]
                    if let rid=added?.id {newPoints=try await points(rid)}
                    note(ScoreQAProbe.beforeEnabled && ScoreQAProbe.beforePoints==[0,0,0,0] && ScoreQAProbe.saved && newPoints==[300,300,200,200],"新規局は正常な0初期値から編集し保存できる")
                    presented=false
                    status += "SCORE_QA_DONE"
                    try status.write(to:reportURL,atomically:true,encoding:.utf8)
                } catch {status += "\nSTOP \((error as NSError).domain) \((error as NSError).code)";try? status.write(to:reportURL,atomically:true,encoding:.utf8)}
            }
    }
}
