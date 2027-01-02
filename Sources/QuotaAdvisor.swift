import Foundation

/// 「现在该用哪家」决策条与 24h 内即将重置的提醒（纯函数，离线可测）。
public struct QuotaAdvice: Equatable {
    public struct Recommendation: Equatable {
        public let platform: String
        public let headroomPct: Int
        public let basis: String
        public let platformID: String
        public let isLocalFallback: Bool
        public let accountLabel: String

        public init(platform: String, headroomPct: Int, basis: String,
                    platformID: String = "", isLocalFallback: Bool = false, accountLabel: String = "") {
            self.platform = platform
            self.headroomPct = headroomPct
            self.basis = basis
            self.platformID = platformID
            self.isLocalFallback = isLocalFallback
            self.accountLabel = accountLabel
        }
    }

    public struct UpcomingReset: Equatable {
        public let platform: String
        public let pool: String
        public let usedPct: Int
        public let resetsAt: TimeInterval
    }

    public let recommended: Recommendation?
    public let nextReset: UpcomingReset?

    public var isEmpty: Bool { recommended == nil && nextReset == nil }
}

public enum QuotaAdvisor {
    public static func advise(platforms: [DetectedLLMRuntime], now: TimeInterval,
                              history: UsageHistory.Snapshot = UsageHistory.Snapshot()) -> QuotaAdvice {
        var candidates: [QuotaAdvice.Recommendation] = []
        var upcoming: [QuotaAdvice.UpcomingReset] = []
        var reportedPlatformCount = 0
        var hasTightOrProjectedFull = false
        var allTightOrProjectedFull = true

        for l in platforms {
            let profile = history.activityProfile(for: l.name)
            let windows: [(pool: String, win: QuotaWindow?)] = [
                ("5h", l.fiveHour),
                (L("周", "weekly"), l.sevenDay),
                (L("月", "monthly"), l.monthly)
            ]
            var validHeadrooms: [(pct: Int, pool: String)] = []
            var projectedFull = false
            for (pool, w) in windows {
                guard let w else { continue }
                let trust = w.trust(now: now)
                guard trust == .reported else { continue }
                let used = w.effectivePct(now: now)
                validHeadrooms.append((max(0, 100 - used), pool))
                if let b = w.burn(now: now, profile: profile), let at = b.exhaustAt,
                   let r = w.resetsAt, at < r {
                    projectedFull = true
                }
                if used >= 50, !w.isRolling, let r = w.resetsAt, r > now, r - now <= 86400 {
                    upcoming.append(QuotaAdvice.UpcomingReset(platform: l.name, pool: pool, usedPct: used, resetsAt: r))
                }
            }
            guard !validHeadrooms.isEmpty else { continue }
            reportedPlatformCount += 1
            let tightest = validHeadrooms.min { $0.pct < $1.pct }!
            if projectedFull || tightest.pct <= 35 { hasTightOrProjectedFull = true }
            if !(projectedFull || tightest.pct <= 15) { allTightOrProjectedFull = false }
            if !projectedFull, tightest.pct >= 10 {
                candidates.append(QuotaAdvice.Recommendation(
                    platform: l.name,
                    headroomPct: tightest.pct,
                    basis: tightest.pool,
                    platformID: l.id
                ))
            }
            // 多账号平台（如 Orca 管理的多个 Antigravity 账号）：把有更充裕余量的备用账号也纳入切换推荐
            if l.accounts.count > 1 {
                for acct in l.accounts where !acct.isActive {
                    let acctWins: [(String, QuotaWindow?)] = [("5h", acct.fiveHour), (L("周", "weekly"), acct.sevenDay)]
                    let valid = acctWins.compactMap { pool, w -> (pct: Int, pool: String)? in
                        guard let w, w.trust(now: now) == .reported else { return nil }
                        return (max(0, 100 - w.effectivePct(now: now)), pool)
                    }
                    guard let acctTight = valid.min(by: { $0.pct < $1.pct }), acctTight.pct >= 40 else { continue }
                    candidates.append(QuotaAdvice.Recommendation(
                        platform: l.name,
                        headroomPct: acctTight.pct,
                        basis: acctTight.pool,
                        platformID: l.id,
                        accountLabel: acct.label
                    ))
                }
            }
        }

        let sortedCandidates = candidates.sorted {
            if $0.headroomPct != $1.headroomPct { return $0.headroomPct > $1.headroomPct }
            return $0.platform < $1.platform
        }

        // 至少有 2 个官方实报平台且存在实质余量差异（或另有平台余量 ≤35% / 预计打满）时才推荐，避免废话；
        // 若所有实报云端平台均吃紧（≤15% 或预计打满）且有本地模型在线，推荐切到本地兜底。
        let rec: QuotaAdvice.Recommendation?
        if reportedPlatformCount >= 2, let best = sortedCandidates.first,
           hasTightOrProjectedFull && best.headroomPct >= 40 {
            rec = best
        } else if reportedPlatformCount >= 2, sortedCandidates.count >= 2,
                  let best = sortedCandidates.first, let worst = sortedCandidates.last,
                  best.headroomPct - worst.headroomPct >= 10 {
            rec = best
        } else if reportedPlatformCount >= 1, allTightOrProjectedFull,
                  let local = platforms.first(where: { $0.isRunning && ($0.tier == "本地" || $0.tier == "Local") }) {
            rec = QuotaAdvice.Recommendation(
                platform: local.name,
                headroomPct: 100,
                basis: L("本地", "local"),
                platformID: local.id,
                isLocalFallback: true
            )
        } else {
            rec = nil
        }

        let nextReset = upcoming.min { $0.resetsAt < $1.resetsAt }
        return QuotaAdvice(recommended: rec, nextReset: nextReset)
    }
}
