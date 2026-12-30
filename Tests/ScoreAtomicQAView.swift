//
//  ScoreAtomicQAView.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

// Isolated emulator verification only. Not included in application target.
// Fixture setup instructions: Tests/ScoreAtomicQA.md.
import SwiftUI
import FirebaseCore
import FirebaseAuth
import FirebaseFirestore

struct ScoreAtomicQAView: View {
    @State private var report = ""
    @State private var started = false

    var body: some View {
        ScrollView { Text(report).font(.caption.monospaced()).padding() }
            .task { guard !started else { return }; started = true; await run() }
    }

    @MainActor private func run() async {
        func note(_ passed: Bool, _ name: String) {
            report += (passed ? "PASS " : "FAIL ") + name + "\n"
            let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("score-atomic-qa.txt")
            try? report.write(to: url, atomically: true, encoding: .utf8)
        }
        guard FirebaseApp.app()?.options.projectID?.hasPrefix("demo-") == true,
              Firestore.firestore().settings.host.hasPrefix("127.0.0.1:"),
              !Firestore.firestore().settings.isSSLEnabled,
              ProcessInfo.processInfo.arguments.contains("-ScoreAtomicQA") else {
            note(false, "Local emulator fixture is required")
            return
        }
        do {
            for _ in 0..<100 where Auth.auth().currentUser == nil {
                try await Task.sleep(for: .milliseconds(200))
            }
            guard Auth.auth().currentUser != nil else { throw ScoreTransactionStore.Failure.unauthorized }
            let recordID = "score-atomic-record", resultID = "score-atomic-result", existingID = "score-atomic-old"
            let db = Firestore.firestore()
            let ref = db.collection("gameRecords").document(recordID).collection("gameResults").document(resultID)
            let result = try await ref.getDocument(source: .server).data(as: GameResult.self)
            let store = ScoreTransactionStore(recordID: recordID, resultID: resultID)
            func values(_ scores: [Int], id: String) -> [Score] {
                zip(result.playerIDs, scores).map { player, point in
                    Score(id: player, gameRecordID: recordID, gameResultID: resultID,
                          gameRoundID: id, playerID: player, points: point, isResting: false)
                }
            }
            func points(_ id: String) async throws -> [Int] {
                let loaded = try await store.loadExisting(roundID: id)
                return result.playerIDs.compactMap { loaded.scoresByPlayer[$0]?.points }
            }
            func rounds() async throws -> [GameRound] {
                try await ref.collection("gameRounds").getDocuments(source: .server).documents
                    .map { try $0.data(as: GameRound.self) }
            }
            let a = try await store.loadExisting(roundID: existingID)
            let b = try await store.loadExisting(roundID: existingID)
            note(try await points(existingID) == [350,300,200,150], "Legacy scores are read without updatedAt")
            try await store.save(result: result, roundID: existingID, expectedRoundNumber: 2, loaded: a,
                                 scores: values([375,275,200,150], id: existingID))
            note(try await points(existingID) == [375,275,200,150], "Successful edit acknowledged as complete server write")
            do {
                try await store.save(result: result, roundID: existingID, expectedRoundNumber: 2, loaded: b,
                                     scores: values([325,325,200,150], id: existingID))
                note(false, "Stale editor must be rejected")
            } catch { note(true, "Stale editor rejected") }
            note(try await points(existingID) == [375,275,200,150], "Rejecting stale editor preserves first edit")

            let fresh = try await store.loadExisting(roundID: existingID)
            try await db.disableNetwork()
            do {
                try await store.save(result: result, roundID: existingID, expectedRoundNumber: 2, loaded: fresh,
                                     scores: values([300,300,200,200], id: existingID))
                note(false, "Offline server write must fail")
            } catch { note(true, "Offline server write rejected") }
            try await db.enableNetwork()
            note(try await points(existingID) == [375,275,200,150], "Offline failure left old values intact")

            let deniedRound = "score-atomic-denied"
            let beforeRevision = try await ref.getDocument(source: .server).data()?["roundWriteRevision"] as? String
            do {
                try await store.save(result: result, roundID: deniedRound, expectedRoundNumber: 2, loaded: nil,
                                     scores: values([Int.max,300,200,150], id: deniedRound))
                note(false, "Invalid score transaction must fail")
            } catch ScoreTransactionStore.Failure.malformed {
                note(true, "Invalid score rejected before transaction")
            } catch {
                note((error as NSError).code == 7, "Rules denied one invalid score in transaction")
            }
            let afterRevision = try await ref.getDocument(source: .server).data()?["roundWriteRevision"] as? String
            let deniedExists = try await ref.collection("gameRounds").document(deniedRound).getDocument(source: .server).exists
            note(beforeRevision == afterRevision && !deniedExists,
                 "Denied score left no partial round and did not advance result revision")
            note(try await points(existingID) == [375,275,200,150], "Denied score left old values intact")

            let maxID = "score-atomic-max-result"
            let maxRef = ref.parent.document(maxID)
            let maxResult = try await maxRef.getDocument(source: .server).data(as: GameResult.self)
            let maxStore = ScoreTransactionStore(recordID: recordID, resultID: maxID)
            let newMaxRound = "score-atomic-21"
            let maxScores = zip(maxResult.playerIDs, [350,300,200,150]).map { player, point in
                Score(id: player, gameRecordID: recordID, gameResultID: maxID,
                      gameRoundID: newMaxRound, playerID: player, points: point, isResting: false)
            }
            do {
                try await maxStore.save(result: maxResult, roundID: newMaxRound, expectedRoundNumber: 21,
                                        loaded: nil, scores: maxScores)
                note(false, "21st round must be rejected")
            } catch ScoreTransactionStore.Failure.limit {
                note(true, "21st round rejected at server-count limit")
            } catch {
                note(false, "Round limit rejected for unexpected reason")
            }
            let maxRounds = try await maxRef.collection("gameRounds").getDocuments(source: .server)
            note(maxRounds.documents.count == 20 &&
                 !maxRounds.documents.contains(where: { $0.documentID == newMaxRound }),
                 "Round limit leaves exactly 20 original rounds")

            let first = "score-atomic-A", second = "score-atomic-B"
            let firstScores = values([350,300,200,150], id: first)
            let secondScores = values([300,300,200,200], id: second)
            func tryNew(_ id: String, _ scores: [Score]) async -> Bool {
                do {
                    try await store.save(result: result, roundID: id, expectedRoundNumber: 2,
                                         loaded: nil, scores: scores)
                    return true
                } catch { return false }
            }
            async let c1 = tryNew(first, firstScores)
            async let c2 = tryNew(second, secondScores)
            let (wonA, wonB) = await (c1, c2)
            note(wonA != wonB, "Exactly one concurrent new round wins")
            let all = try await rounds()
            note(all.map(\.roundNumber).sorted() == [1,2], "No duplicate round number")
            let wonID = wonA ? first : second
            let lostID = wonA ? second : first
            let expected = wonA ? [350,300,200,150] : [300,300,200,200]
            note(try await points(wonID) == expected, "Winning round contains all participant scores")
            note(!(try await ref.collection("gameRounds").document(lostID).getDocument(source: .server)).exists,
                 "Losing round document does not exist")
            note(!(await tryNew(wonID, values(expected, id: wonID))), "Same new round ID retry cannot duplicate")
            let before = try await store.loadExisting(roundID: existingID)
            try await store.deleteRound(id: existingID)
            let renumbered = try await rounds()
            note(renumbered.map(\.roundNumber) == [1], "Delete and renumber succeeded together")
            do {
                try await store.save(result: result, roundID: existingID, expectedRoundNumber: 2, loaded: before,
                                     scores: values([375,275,200,150], id: existingID))
                note(false, "Deleted round cannot be resurrected")
            } catch { note(true, "Deleted round edit rejected") }
            let children = try await ref.collection("gameRounds").document(existingID).collection("scores")
                .getDocuments(source: .server)
            note(children.isEmpty, "Deleted round score documents gone")
            try await store.deleteResult()
            note(!(try await ref.getDocument(source: .server)).exists, "Result document deleted")
            note(true, "SCORE_ATOMIC_QA_DONE")
        } catch {
            try? await Firestore.firestore().enableNetwork()
            note(false, "STOP " + error.localizedDescription)
        }
    }
}
