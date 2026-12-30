//
//  CatalogQA.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

// Isolated simulator/emulator only; do not include in the shipping target.
// See CatalogQA.md for fixture setup.
import Foundation
import FirebaseCore
import FirebaseAuth
import FirebaseFirestore

@MainActor
enum CatalogQA {
    static func run() async {
        var report = ""
        func note(_ passed: Bool, _ label: String) {
            report += (passed ? "PASS " : "FAIL ") + label + "\n"
            let path = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("catalog-qa.txt")
            try? report.write(to: path, atomically: true, encoding: .utf8)
        }
        let db = Firestore.firestore()
        guard FirebaseApp.app()?.options.projectID?.hasPrefix("demo-") == true,
              db.settings.host.hasPrefix("127.0.0.1:"), !db.settings.isSSLEnabled,
              Auth.auth().currentUser != nil else {
            note(false, "Local emulator and authenticated synthetic user required")
            return
        }
        func attempt(_ body: () async throws -> Void) async -> Bool {
            do { try await body(); return true } catch { return false }
        }
        func makeResult(_ id: String, recordID: String, players: [String], title: String = "Catalog fixture") -> GameResult {
            GameResult(id: id, gameRecordID: recordID, date: Date(timeIntervalSince1970: 1_800_000_000),
                       title: title, rate: 50, basePoints: 25000, playerIDs: players)
        }
        do {
            let storage = FirestoreStorage()
            let id = "catalog-qa-record"
            let ref = db.collection("gameRecords").document(id)
            let players = ref.collection("players")
            let results = ref.collection("gameResults")
            func revision() async throws -> String? {
                try await ref.getDocument(source: .server).data()?["catalogRevision"] as? String
            }

            do {
                _ = try await storage.addPlayer(to: id, name: String(repeating: "長", count: 201), submissionID: "too-long")
                note(false, "Player name length bound")
            } catch {
                note(!(try await players.document("too-long").getDocument(source: .server).exists), "Player name length bound prevents writes")
            }
            note(try await revision() == nil, "Old record remains unmodified after invalid input")
            let p1 = try await storage.addPlayer(to: id, name: " A ", submissionID: "p1")
            let initialRevision = try await revision()
            let p1Exists = try await players.document("p1").getDocument(source: .server).exists
            note(p1.id == "p1" && p1.name == "A" && initialRevision?.count == 36 && p1Exists,
                 "Player add waits for server and initializes legacy parent revision")
            _ = try await storage.addPlayer(to: id, name: "A", submissionID: "p1")
            let retryPlayerRevision = try await revision()
            let retryPlayerCount = try await players.getDocuments(source: .server).documents.count
            note(retryPlayerRevision == initialRevision && retryPlayerCount == 1, "Player retry same ID does not duplicate or change revision")
            do {
                _ = try await storage.addPlayer(to: id, name: "A", submissionID: "duplicate")
                note(false, "Duplicate name rejected")
            } catch { note(true, "Duplicate name rejected") }

            try await db.disableNetwork()
            let offlineAdd = await attempt {
                _ = try await storage.addPlayer(to: id, name: "Offline", submissionID: "offline")
            }
            try await db.enableNetwork()
            let offlinePlayerExists = try await players.document("offline").getDocument(source: .server).exists
            note(!offlineAdd && !offlinePlayerExists,
                 "Offline player add fails without partial data")

            try await storage.updatePlayer(in: id, playerID: "p1", name: " Renamed ")
            note((try await players.document("p1").getDocument(source: .server).data()?["name"] as? String) == "Renamed",
                 "Player rename acknowledged")
            let dupA = Task { await attempt { _ = try await storage.addPlayer(to: id,name:"Same",submissionID:"same-a") } }
            let dupB = Task { await attempt { _ = try await storage.addPlayer(to: id,name:"Same",submissionID:"same-b") } }
            let duplicateOutcomes = await [dupA.value, dupB.value]
            let sameCount = try await players.whereField("name", isEqualTo: "Same").getDocuments(source: .server).documents.count
            note(duplicateOutcomes.filter { $0 }.count == 1 && sameCount == 1,
                 "Concurrent same name creates only one player")
            let unused = try await storage.addPlayer(to: id, name:"Unused", submissionID:"unused")
            try await storage.deletePlayer(in: id, playerID: unused.id!)
            let archived = try await players.document("unused").getDocument(source: .server)
            note(archived.exists && (archived.data()?["archived"] as? Bool) == true &&
                 (archived.data()?["name"] as? String) == "Unused", "Player delete archives and preserves ID/name")

            let beforeInvalid = try await revision()
            let invalidIDs = await attempt { try await storage.addGameResult(makeResult("bad-missing", recordID:id,players:["missing"]), to:id) }
            let archivedIDs = await attempt { try await storage.addGameResult(makeResult("bad-archived", recordID:id,players:["unused"]),to:id) }
            let invalidTitle = await attempt {
                try await storage.addGameResult(makeResult("bad-title",recordID:id,players:["p1"],
                                                            title:String(repeating:"長",count:201)),to:id)
            }
            let invalidResultsEmpty = try await results.getDocuments(source: .server).documents.isEmpty
            let invalidRevision = try await revision()
            note(!invalidIDs && !archivedIDs && !invalidTitle &&
                 invalidResultsEmpty && invalidRevision == beforeInvalid,
                 "Result create refuses missing/archived player or excessive title, no partial data")

            let result = makeResult("result", recordID:id,players:["p1"])
            try await storage.addGameResult(result,to:id)
            let resultSnapshot = try await results.document("result").getDocument(source: .server)
            let committedRevision = try await revision()
            let parentUpdated = try await ref.getDocument(source: .server).data()?["updatedAt"] is Timestamp
            note(resultSnapshot.exists && resultSnapshot.data()?["updatedAt"] is Timestamp &&
                 parentUpdated && committedRevision != beforeInvalid, "Result create and parent timestamp/revision commit together")
            try await storage.addGameResult(result,to:id)
            let retryResultRevision = try await revision()
            let retryResultCount = try await results.getDocuments(source: .server).documents.count
            note(retryResultRevision == committedRevision && retryResultCount == 1,
                 "Result retry same ID is read-only success")
            let used = await attempt { try await storage.deletePlayer(in:id,playerID:"p1") }
            let usedArchived = try await players.document("p1").getDocument(source: .server).data()?["archived"] as? Bool
            note(!used && usedArchived != true,
                 "Player referred to by a result with no scores cannot be archived")
            try await db.disableNetwork()
            let offlineResult = await attempt { try await storage.addGameResult(makeResult("offline-result", recordID:id,players:["p1"]),to:id) }
            try await db.enableNetwork()
            let offlineResultExists = try await results.document("offline-result").getDocument(source: .server).exists
            let offlineResultRevision = try await revision()
            note(!offlineResult && !offlineResultExists && offlineResultRevision == committedRevision, "Offline result create leaves no document or parent revision")

            _ = try await storage.addPlayer(to:id,name:"Race",submissionID:"race")
            let creation = Task { await attempt { try await storage.addGameResult(makeResult("race-result", recordID:id,players:["race"]),to:id) } }
            let deletion = Task { await attempt { try await storage.deletePlayer(in:id,playerID:"race") } }
            let raceOutcomes = await [creation.value, deletion.value]
            let racePlayer = try await players.document("race").getDocument(source:.server)
            let raceResult = try await results.document("race-result").getDocument(source:.server)
            note(raceOutcomes.filter { $0 }.count == 1 && racePlayer.exists &&
                 !(raceResult.exists && racePlayer.data()?["archived"] as? Bool == true),
                 "Concurrent result creation and player deletion cannot orphan a reference")

            // Seed 9 active players and 99 results in separate synthetic records.
            let pLimit = "catalog-qa-player-limit"
            let pA = Task { await attempt { _ = try await storage.addPlayer(to:pLimit,name:"10A",submissionID:"10a") } }
            let pB = Task { await attempt { _ = try await storage.addPlayer(to:pLimit,name:"10B",submissionID:"10b") } }
            let pLimitOutcomes = await [pA.value,pB.value]
            let pCount = try await db.collection("gameRecords").document(pLimit).collection("players").getDocuments(source:.server).documents.count
            let pExtra = await attempt { _ = try await storage.addPlayer(to:pLimit,name:"11",submissionID:"11") }
            note(pLimitOutcomes.filter{$0}.count == 1 && pCount == 10 && !pExtra,
                 "Concurrent player adds honor server limit of ten")

            let rLimit = "catalog-qa-result-limit"
            let rA = Task { await attempt { try await storage.addGameResult(makeResult("100a",recordID:rLimit,players:["cap1"]),to:rLimit) } }
            let rB = Task { await attempt { try await storage.addGameResult(makeResult("100b",recordID:rLimit,players:["cap1"]),to:rLimit) } }
            let rOutcomes = await [rA.value,rB.value]
            let rCount = try await db.collection("gameRecords").document(rLimit).collection("gameResults").getDocuments(source:.server).documents.count
            let rExtra = await attempt { try await storage.addGameResult(makeResult("101",recordID:rLimit,players:["cap1"]),to:rLimit) }
            note(rOutcomes.filter{$0}.count == 1 && rCount == 100 && !rExtra,
                 "Concurrent result adds honor server limit of one hundred")

            // Existing complete result/round legacy referential safety is checked separately.
            note(true, "DONE")
        } catch {
            try? await db.enableNetwork()
            note(false, "Unexpected test failure: \(error.localizedDescription)")
        }
    }
}
