import Foundation

/// 只记录本次运行观察到的新里程碑；启动、跨日和配置变化时重新建立基线。
private struct MilestoneTracker {
    private struct Context: Equatable {
        let day: String
        let step: Double
        let revision: Int
        let valueScale: Double
    }

    private var context: Context?
    private var highestBucket: Double = 0

    mutating func advance(value: Double, day: String, step: Double, revision: Int, valueScale: Double = 1) -> Bool {
        let bucket = floor(value / step)
        let nextContext = Context(day: day, step: step, revision: revision, valueScale: valueScale)
        guard context == nextContext else {
            context = nextContext
            highestBucket = bucket
            return false
        }
        guard bucket > highestBucket else { return false }
        highestBucket = bucket
        return true
    }
}

struct IncomeMilestoneTracker {
    private var milestones = MilestoneTracker()

    mutating func shouldCelebrate(earned: Double, day: String, enabled: Bool, step: Double,
                                  revision: Int, incomeMultiplier: Double = 1) -> Bool {
        let displayedCents = earned * incomeMultiplier * 100
        guard enabled, AppSettings.validIncomeCelebrationStep(step), displayedCents.isFinite,
              incomeMultiplier >= 0 else {
            milestones = MilestoneTracker()
            return false
        }
        // 先对齐界面的分位，再判断是否跨过整元档位。
        let cents = max(0, displayedCents).rounded()
        return milestones.advance(value: cents, day: day, step: step * 100, revision: revision,
                                  valueScale: incomeMultiplier)
    }
}

struct WorkEncouragementTracker {
    private var milestones = MilestoneTracker()

    mutating func shouldEncourage(in store: AppStore) -> Bool {
        let interval = store.settings.encouragementMinutes
        guard store.settings.workEncouragementEnabled, store.isConfigured,
              AppSettings.encouragementMinuteRange.contains(interval) else {
            milestones = MilestoneTracker()
            return false
        }

        let worked = store.workedSecondsToday
        let step = Double(interval * 60)
        return milestones.advance(value: worked, day: AppStore.dayKey(store.now), step: step,
                                  revision: store.incomeSettingsRevision)
            && store.status == .working && store.secondsToLunchEnd == nil
            && worked.truncatingRemainder(dividingBy: step) < 5
    }
}
