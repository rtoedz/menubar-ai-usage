import XCTest
@testable import AIUsageBar

final class WindowTests: XCTestCase {
    func testKindByLength() {
        XCTAssertEqual(LimitWindow.kind(forLength: 5 * 3600), .short)
        XCTAssertEqual(LimitWindow.kind(forLength: 7 * 86400), .weekly)
        XCTAssertEqual(LimitWindow.kind(forLength: 30 * 86400), .other)
    }

    func testAlertLevels() {
        XCTAssertNil(AlertMonitor.levelToFire(percent: 79.9, alreadyFired: 0))
        XCTAssertEqual(AlertMonitor.levelToFire(percent: 80, alreadyFired: 0), 80)
        XCTAssertNil(AlertMonitor.levelToFire(percent: 90, alreadyFired: 80))
        XCTAssertEqual(AlertMonitor.levelToFire(percent: 96, alreadyFired: 80), 95)
        // Jumping straight past both levels fires once, at the higher one.
        XCTAssertEqual(AlertMonitor.levelToFire(percent: 100, alreadyFired: 0), 95)
        XCTAssertNil(AlertMonitor.levelToFire(percent: 100, alreadyFired: 95))
    }
}

@MainActor
final class CodexMappingTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func live(_ obj: [String: Any]) -> ProviderSnapshot? {
        let data = try! JSONSerialization.data(withJSONObject: obj)
        return CodexProvider.mapLive(data, account: nil, at: now, source: .live)
    }

    func testPrimaryCanBeWeekly() {
        let snap = live([
            "plan_type": "prolite",
            "rate_limit": [
                "primary_window": ["used_percent": 9, "limit_window_seconds": 604_800, "reset_after_seconds": 3600],
            ],
        ])
        XCTAssertEqual(snap?.plan, "Pro 5x")
        XCTAssertNil(snap?.short)
        XCTAssertEqual(snap?.weekly?.percent, 9)
        XCTAssertEqual(snap?.weekly?.resetsAt, now.addingTimeInterval(3600))
    }

    func testShortAndWeekly() {
        let snap = live([
            "plan_type": "plus",
            "rate_limit": [
                "primary_window": ["used_percent": 42, "limit_window_seconds": 18_000, "reset_at": 1_800_003_600],
                "secondary_window": ["used_percent": 18, "limit_window_seconds": 604_800, "reset_at": 1_800_300_000],
            ],
        ])
        XCTAssertEqual(snap?.short?.percent, 42)
        XCTAssertEqual(snap?.weekly?.percent, 18)
    }

    func testGarbageIsRejected() {
        XCTAssertNil(live(["unexpected": true]))
        XCTAssertNil(CodexProvider.mapLive(Data("not json".utf8), account: nil, at: now, source: .live))
    }

    func testDetails() {
        let rows = CodexProvider.details([
            "model_usage": [
                "gpt-a": ["available": false, "available_at": 1_800_007_200],
                "gpt-b": ["available": true],
            ],
            "rate_limit_reset_credits": ["available_count": 2, "applicable_available_count": 1],
            "spend_control": ["reached": true],
        ], now: now)
        XCTAssertEqual(rows.map(\.id), ["model-gpt-a", "model-gpt-b", "resets", "spend"])
        XCTAssertTrue(rows[0].text.hasPrefix("gpt-a locked"))
        XCTAssertEqual(rows[0].tone, .warn)
        XCTAssertEqual(rows[2].text, "2 limit resets available (1 usable now)")
        XCTAssertEqual(rows[3].tone, .bad)
    }

    func testDetailsMissingFieldsGiveNothing() {
        XCTAssertTrue(CodexProvider.details([:], now: now).isEmpty)
    }

    func testLocalLog() {
        let snap = CodexProvider.mapLocal([
            "primary": ["used_percent": 42.0, "window_minutes": 300, "resets_at": 1_800_007_200],
            "secondary": ["used_percent": 18.0, "window_minutes": 10_080, "resets_at": 1_800_300_000],
            "plan_type": "plus",
        ], at: now, account: nil)
        XCTAssertEqual(snap.source, .localLog)
        XCTAssertEqual(snap.short?.percent, 42)
        XCTAssertEqual(snap.weekly?.percent, 18)
    }

    func testPlanLabels() {
        XCTAssertEqual(CodexProvider.planLabel("prolite"), "Pro 5x")
        XCTAssertEqual(CodexProvider.planLabel("PRO"), "Pro")
        XCTAssertEqual(CodexProvider.planLabel("new_tier"), "New Tier")
        XCTAssertNil(CodexProvider.planLabel(""))
    }
}

final class ProjectionTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func samples(_ values: [Double], every step: TimeInterval = 120) -> [UsageSample] {
        values.enumerated().map { i, v in
            UsageSample(t: now.timeIntervalSince1970 - Double(values.count - 1 - i) * step, session: v, weekly: 0)
        }
    }

    func testRisingHitsLimitBeforeReset() {
        let out = UsageProjection.evaluate(samples: samples([50, 54, 58, 62, 66]), now: now,
                                           resetsAt: now.addingTimeInterval(4 * 3600))
        guard case .hitsLimit(let secs) = out else { return XCTFail("got \(out)") }
        // 2 points/minute from 66% leaves 17 minutes.
        XCTAssertEqual(secs, 17 * 60, accuracy: 60)
    }

    func testFlatIsIdle() {
        let out = UsageProjection.evaluate(samples: samples([30, 30, 30, 30]), now: now,
                                           resetsAt: now.addingTimeInterval(3600))
        guard case .idle = out else { return XCTFail("got \(out)") }
    }

    func testFullIsLimitReached() {
        let out = UsageProjection.evaluate(samples: samples([99, 100]), now: now,
                                           resetsAt: now.addingTimeInterval(3600))
        guard case .limitReached = out else { return XCTFail("got \(out)") }
    }

    func testNoSamples() {
        guard case .collecting = UsageProjection.evaluate(samples: [], now: now, resetsAt: now) else {
            return XCTFail()
        }
    }
}

@MainActor
final class PricingTests: XCTestCase {
    func testCost() {
        let p = ModelPrice(input: 2e-06, output: 1e-05, cacheRead: 1e-07, cacheWrite: 2.5e-06)
        let c = TokenCounts(input: 1_000_000, output: 100_000, cacheRead: 10_000_000, cacheCreate: 200_000)
        // 2 + 1 + 1 + 0.5
        XCTAssertEqual(p.cost(c), 4.5, accuracy: 1e-9)
    }

    func testCacheFallsBackToInputPrice() {
        let p = ModelPrice(input: 1e-06, output: 0, cacheRead: nil, cacheWrite: nil)
        XCTAssertEqual(p.cost(TokenCounts(cacheRead: 1_000_000, cacheCreate: 1_000_000)), 2, accuracy: 1e-9)
    }

    func testDateSuffixAndNoFuzzyMatch() {
        let store = PricingStore(persistent: false)
        XCTAssertNotNil(store.price(for: "claude-haiku-4-5"))
        XCTAssertNotNil(store.price(for: "claude-haiku-4-5-20251001"))
        XCTAssertNil(store.price(for: "claude-haiku-4-5-turbo"))
        XCTAssertNil(store.price(for: "made-up-model"))
    }

    func testSummaryCountsUnpriced() {
        let t = 1_800_000_000
        let buckets = [
            Bucket(key: BucketKey(t: t, model: "priced", project: "a"),
                   counts: TokenCounts(input: 1_000_000, requests: 1)),
            Bucket(key: BucketKey(t: t, model: "unpriced", project: "a"),
                   counts: TokenCounts(input: 500, requests: 1)),
        ]
        let s = ModelsSummary.make(from: [(.codex, buckets)], since: Date(timeIntervalSince1970: TimeInterval(t - 60)),
                                   price: { $0 == "priced" ? ModelPrice(input: 3e-06, output: 0, cacheRead: nil, cacheWrite: nil) : nil })
        XCTAssertEqual(s.cost, 3, accuracy: 1e-9)
        XCTAssertEqual(s.unpricedTokens, 500)
        XCTAssertEqual(s.total.requests, 2)
    }

    func testDollars() {
        XCTAssertEqual(Fmt.dollars(59.416), "$59.42")
        XCTAssertEqual(Fmt.dollars(1234.4), "$1,234")
    }
}

final class TitleWindowTests: XCTestCase {
    private func snap(short: Double, shortResets: Date?, weekly: Double) -> ProviderSnapshot {
        ProviderSnapshot(windows: [
            LimitWindow(kind: .short, percent: short, resetsAt: shortResets, length: 5 * 3600),
            LimitWindow(kind: .weekly, percent: weekly, resetsAt: Date().addingTimeInterval(86400), length: 7 * 86400),
        ], fetchedAt: Date(), source: .mock)
    }

    func testShortIsShownEvenWhenWeeklyIsHigher() {
        let s = snap(short: 3, shortResets: Date().addingTimeInterval(3600), weekly: 20)
        XCTAssertEqual(s.titleWindow(.auto)?.window.kind, .weekly)
        XCTAssertEqual(s.titleWindow(.short)?.window.kind, .short)
        XCTAssertEqual(s.titleWindow(.short)?.live, true)
        XCTAssertEqual(s.titleWindow(.weekly)?.window.percent, 20)
    }

    func testResetShortWindowIsNotLive() {
        let s = snap(short: 40, shortResets: nil, weekly: 20)
        XCTAssertEqual(s.titleWindow(.short)?.live, false)
    }

    func testMissingWindowFallsBackToMostUsed() {
        let s = ProviderSnapshot(windows: [
            LimitWindow(kind: .weekly, percent: 9, resetsAt: Date().addingTimeInterval(86400), length: 7 * 86400),
        ], fetchedAt: Date(), source: .mock)
        XCTAssertEqual(s.titleWindow(.short)?.window.kind, .weekly)
    }
}
