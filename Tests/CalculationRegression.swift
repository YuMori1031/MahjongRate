//
//  CalculationRegression.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

import Foundation

@main struct CalculationRegression {
    static func main() {
        var passed = 0
        func check(_ condition: @autoclosure () -> Bool, _ name: String) {
            guard condition() else { fatalError("FAIL " + name) }
            passed += 1
            print("PASS " + name)
        }
        let ids = ["a","b","c","d"]
        let roster5 = ids + ["e"]
        func result(ids: [String] = ids, rate: Double = 50, base: Int = 25000,
                    rule: SettlementRule? = nil) -> GameResult {
            GameResult(id:"s", gameRecordID:"r", date:.distantPast, title:"fixture", rate:rate,
                       basePoints:base, settlementRule:rule, playerIDs:ids)
        }
        func score(_ id:String,_ pts:Int,_ resting:Bool=false,_ round:String="n")->Score {
            Score(id:id,gameRecordID:"r",gameResultID:"s",gameRoundID:round,playerID:id,
                  points:pts,isResting:resting)
        }
        let old=result()
        let r1=[score("a",125),score("b",0,true),score("c",0,true),score("d",0,true)]
        let r2=[score("a",62,false,"n2"),score("b",0,true,"n2"),score("c",0,true,"n2"),score("d",0,true,"n2")]
        check(old.validatedActiveScores(for:RoundScoreSnapshot(scores:r1))?.count == 1,
              "legacy one participant + explicit resting are valid")
        check(old.balances(for:[r1,r2])["a"] == -1550,"legacy historical rounding preserved exactly")
        check(old.validatedActiveScores(for:RoundScoreSnapshot(scores:Array(r1.dropLast()))) == nil,
              "missing resting document is incomplete, not implicit absence")
        check(old.validatedActiveScores(for:RoundScoreSnapshot(scores:[r1[0],r1[0],r1[2],r1[3]])) == nil,
              "duplicated player document rejected")
        check(old.validatedActiveScores(for:RoundScoreSnapshot(scores:[r1[0],r1[1],r1[2],score("z",0,true)])) == nil,
              "wrong participant rejected")
        check(old.validatedActiveScores(for:RoundScoreSnapshot(scores:[r1[0],r1[1],r1[2],score("d",1,true)])) == nil,
              "nonzero resting is invalid")
        let five=result(ids:roster5)
        let complete5=r1+[score("e",0,true)]
        check(five.validatedActiveScores(for:RoundScoreSnapshot(scores:complete5))?.count == 1,
              "five registered player round and resting rows valid")
        let historical=RoundScoreSnapshot(expectedPlayerIDs:ids,roundID:"n",scores:r1)
        check(five.validatedActiveScores(for:historical)?.count == 1,
              "historical roster survives adding fifth participant")
        check(five.balances(for:[historical])["a"] == old.balances(for:[r1])["a"],
              "old balance unchanged with later roster addition")
        check(five.validatedActiveScores(for:RoundScoreSnapshot(scores:r1)) == nil,
              "no historical roster manifest means partial five-player round")
        check(five.validatedActiveScores(for:RoundScoreSnapshot(expectedPlayerIDs:ids,roundID:"n",scores:Array(r1.dropLast()))) == nil,
              "historical manifest does not make a truly incomplete round valid")
        let settlement=result(ids:roster5,rule:SettlementRule(returnPoints:30000,uma:[20,10,-10,-20]))
        let valid=[score("a",350),score("b",300),score("c",200),score("d",150),score("e",0,true)]
        let lines=settlement.settlement(valid)
        check(lines?.count == 4 && abs(lines!.values.map { $0.balance }.reduce(0,+)) < 0.00001,
              "four seats and registered fifth resting, settlement balances zero")
        check(settlement.settlement(Array(valid.dropLast())) == nil,
              "settlement also rejects missing resting document")
        check(settlement.settlement([valid[0],valid[1],valid[2],score("d",149),valid[4]]) == nil,
              "settlement total points still validated")
        let tie=[score("a",300),score("b",300),score("c",200),score("d",200),score("e",0,true)]
        let tied=settlement.settlement(tie)
        check(tied?["a"]?.rank == 1 && tied?["b"]?.rank == 1 && tied?["c"]?.rank == 3 &&
              tied?["a"]?.balance == tied?["b"]?.balance,"tie ranking and bonus split preserved")
        var stats: [String:PlayerStatistics] = [:]
        let ex=PlayerStatistics.append(five,rounds:[historical,RoundScoreSnapshot(expectedPlayerIDs:ids,scores:Array(r1.dropLast()))],names:[:],to:&stats)
        check(ex == 1 && stats["a"]?.count == 1 && stats["a"]?.total == old.balances(for:[r1])["a"] && stats["b"] == nil,
              "stats excludes incomplete, counts only active, shares balance with detail")
        for rate in [Double.nan,Double.infinity,-1,1_000_001] {
            let invalid=result(rate:rate)
            check(invalid.balances(for:[r1]).isEmpty && invalid.rateDisplay == "不正な値",
                  "invalid rate excluded and safe display")
        }
        check(result(base:Int.max).balances(for:[r1]).isEmpty,"extreme base rejected")
        check(result(rule:SettlementRule(returnPoints:Int.min,uma:[0,0,0,0])).settlement(r1) == nil,
              "extreme return points rejected")
        check(result(rule:SettlementRule(returnPoints:30000,uma:[Int.max,0,0,0])).settlement(r1) == nil,
              "extreme invalid uma rejected without overflow")
        check(old.validatedActiveScores(for:RoundScoreSnapshot(scores:[score("a",Int.min),r1[1],r1[2],r1[3]])) == nil,
              "extreme score rejected without abs overflow")
        check(result(rate:12.5).rateDisplay != "不正な値","finite legacy fractional rate retained")
        print("CALCULATION_QA_DONE \(passed)")
    }
}
