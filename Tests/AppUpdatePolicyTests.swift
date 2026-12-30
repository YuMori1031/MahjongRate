//
//  AppUpdatePolicyTests.swift
//  MahjongRate
//
//  Created by Yusuke Mori on 2026/12/31.
//

// Local in-process URLProtocol fixtures; no requests to production.
import Foundation

private final class UpdateURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            guard let handler = Self.handler else { throw URLError(.badServerResponse) }
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

@main
struct AppUpdatePolicyTests {
    @MainActor static func main() async throws {
        var n = 0
        func check(_ condition: Bool, _ name: String) {
            precondition(condition, name); n += 1; print("PASS \(n) \(name)")
        }
        func payload(_ latest: String, _ minimum: String, schema: Int = 1) -> Data {
            Data("{\"schemaVersion\":\(schema),\"latestVersion\":\"\(latest)\",\"minimumSupportedVersion\":\"\(minimum)\"}".utf8)
        }
        func policy(_ latest: String, _ minimum: String) throws -> AppUpdatePolicy {
            try AppUpdatePolicy.decode(payload(latest,minimum))
        }
        let current = AppVersion("2.0.0")!
        check(AppVersion("2.10.0")! > AppVersion("2.9.0")!, "numeric minor ordering")
        check(AppVersion("10.0.0")! > AppVersion("9.999.999")!, "numeric major ordering")
        check(AppVersion("2.0.10")! > AppVersion("2.0.9")!, "numeric patch ordering")
        for invalid in ["", "2", "2.0", "2.0.0.1", "02.0.0", "0.0.0", "2.-1.0", "2.0.1000", "２.0.0", "2.0.0 ", "2.0.beta"] {
            check(AppVersion(invalid) == nil, "reject version \(invalid.debugDescription)")
        }
        let baseline=try policy("2.0.0","2.0.0"), recommended=try policy("2.1.0","2.0.0"), forced=try policy("2.2.0","2.1.0")
        check(baseline.notice(for:current) == .none, "baseline no notice")
        check(recommended.notice(for:current) == .recommended(AppVersion("2.1.0")!), "recommended")
        check(forced.notice(for:current) == .required(latest:AppVersion("2.2.0")!, minimum:AppVersion("2.1.0")!), "required")
        check(baseline.notice(for:AppVersion("2.0.1")!) == .none, "newer installed build not blocked")
        for invalid in [payload("2.0.0","2.1.0"), payload("2.1.0","2.0.0",schema:2),Data("{}".utf8),Data("html".utf8),Data(repeating:32,count:4097),Data()] {
            check((try? AppUpdatePolicy.decode(invalid)) == nil,"reject bad schema/order/size")
        }
        check(AppUpdatePolicy.appStoreURL.absoluteString == "https://apps.apple.com/jp/app/id6757226979","fixed App Store link")
        let defaultsName = "update-policy-qa-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: defaultsName)!
        defer { defaults.removePersistentDomain(forName:defaultsName) }
        var time: TimeInterval = 0
        var calls = 0
        var answer: Result<AppUpdatePolicy,Error> = .success(recommended)
        let fetch: () async throws -> AppUpdatePolicy = {
            calls += 1
            try await Task.sleep(for:.milliseconds(40))
            return try answer.get()
        }
        let model = AppUpdateModel(currentVersion:"2.0.0",defaults:defaults,now:{time},fetchPolicy:fetch)
        async let first: Void = model.check()
        async let second: Void = model.check()
        _ = await (first,second)
        check(calls == 1 && model.notice == .recommended(AppVersion("2.1.0")!),"duplicate request suppressed")
        model.dismissRecommendation()
        check(model.notice == .none && !model.requiresUpdate,"dismiss optional")
        time=899; await model.check()
        check(calls == 1,"foreground success cache interval")
        time=900; await model.check()
        check(calls == 2 && model.notice == .none,"same version stays dismissed")
        let restarted=AppUpdateModel(currentVersion:"2.0.0",defaults:defaults,now:{time},fetchPolicy:fetch)
        await restarted.check()
        check(restarted.notice == .none,"same version dismissed after new instance")
        time=1800; answer = .success(forced); await model.check()
        check(model.requiresUpdate,"valid policy blocks below minimum despite dismissal")
        model.dismissRecommendation()
        check(model.requiresUpdate,"required policy cannot be dismissed")
        time=1802; await model.check(manual:true)
        check(calls == 4,"manual duplicate suppressed")
        time=1805; answer = .failure(URLError(.timedOut)); await model.check(manual:true)
        check(!model.requiresUpdate && model.notice == .none,"failure after required releases false blockage")
        time=1864; await model.check()
        check(calls == 5,"failure retry throttle")
        time=1865; answer = .success(forced); await model.check()
        check(calls == 6 && model.requiresUpdate,"foreground retry recovers")
        time=1870; answer = .success(baseline); await model.check(manual:true)
        check(calls == 7 && model.notice == .none,"remote correction releases gate")
        time=2770; answer = .success(try policy("2.2.0","2.0.0")); await model.check()
        check(model.notice == .recommended(AppVersion("2.2.0")!),"different update shown")
        let invalidModel=AppUpdateModel(currentVersion:"bad",defaults:defaults,now:{time},fetchPolicy:fetch)
        let before=calls; await invalidModel.check()
        check(calls == before && invalidModel.notice == .none,"invalid local version stays unblocked")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [UpdateURLProtocol.self]
        let session = URLSession(configuration:config)
        defer { session.invalidateAndCancel(); UpdateURLProtocol.handler = nil }
        for (status,type,body,expected) in [
            (200,"application/json",payload("2.0.0","2.0.0"),true),
            (404,"application/json",payload("2.0.0","2.0.0"),false),
            (200,"text/html",payload("2.0.0","2.0.0"),false),
            (200,"application/json",Data("{}".utf8),false)
        ] {
            UpdateURLProtocol.handler = { request in
                precondition(request.url == AppUpdatePolicy.endpoint && request.timeoutInterval == 4)
                return (HTTPURLResponse(url:request.url!,statusCode:status,httpVersion:"HTTP/1.1",headerFields:["Content-Type":type])!,body)
            }
            let value = try? await AppUpdatePolicy.fetch(session:session)
            check((value != nil) == expected,"URLSession HTTP \(status) \(type) fixture")
        }
        UpdateURLProtocol.handler = {_ in throw URLError(.timedOut)}
        let timedOut = try? await AppUpdatePolicy.fetch(session:session)
        check(timedOut == nil,"URLSession timeout propagated")
        print("TOTAL \(n)")
    }
}
