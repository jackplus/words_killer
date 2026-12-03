//
//  WidgetAndDeepLinkTests.swift
//  Words killerTests
//
//

import Foundation
import Testing
@testable import Words_killer

@Suite("小组件快照、每日一词与深度链接测试")
@MainActor
struct WidgetAndDeepLinkTests {
    private let baseDate = Date(timeIntervalSince1970: 1_760_000_000)

    private var utcCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }

    @Test("每日一词优先级：到期旧词 > 收藏未掌握 > 未学习新词 > 兜底词池，且同日确定性稳定")
    func dailyWordSelectorRespectsPriorityAndDeterminism() throws {
        let due = makeWord("due-1")
        let starredUnmastered = makeWord("star-1")
        let starredMastered = makeWord("star-mastered")
        let unseen = makeWord("unseen-1")
        let scheduled = makeWord("sched-1")

        let all = [scheduled, unseen, starredMastered, starredUnmastered, due]

        let fullProgress: [String: WordProgress] = [
            due.id: WordProgress(wordID: due.id, language: .english, masteryLevel: 2, reviewCount: 1, nextReviewDate: baseDate.addingTimeInterval(-60)),
            starredUnmastered.id: WordProgress(wordID: starredUnmastered.id, language: .english, masteryLevel: 1, reviewCount: 1, nextReviewDate: baseDate.addingTimeInterval(3600), isFavorite: true),
            starredMastered.id: WordProgress(wordID: starredMastered.id, language: .english, masteryLevel: 4, reviewCount: 5, nextReviewDate: baseDate.addingTimeInterval(86400), isFavorite: true),
            scheduled.id: WordProgress(wordID: scheduled.id, language: .english, masteryLevel: 3, reviewCount: 3, nextReviewDate: baseDate.addingTimeInterval(86400))
        ]

        // 1. Due words win first
        #expect(DailyWordSelector.selectDailyWord(from: all, progressMap: fullProgress, date: baseDate, calendar: utcCalendar)?.id == due.id)

        // 2. Without due words, starred unmastered wins over mastered favorites & unseen
        let withoutDue = [scheduled, unseen, starredMastered, starredUnmastered]
        #expect(DailyWordSelector.selectDailyWord(from: withoutDue, progressMap: fullProgress, date: baseDate, calendar: utcCalendar)?.id == starredUnmastered.id)

        // 3. Without due or starred unmastered, unseen wins over scheduled
        let withoutStarred = [scheduled, unseen, starredMastered]
        #expect(DailyWordSelector.selectDailyWord(from: withoutStarred, progressMap: fullProgress, date: baseDate, calendar: utcCalendar)?.id == unseen.id)

        // 4. Fallback to scheduled words when everything is mastered/scheduled
        #expect(DailyWordSelector.selectDailyWord(from: [scheduled], progressMap: fullProgress, date: baseDate, calendar: utcCalendar)?.id == scheduled.id)

        // 5. Same day deterministic selection & offset cycling
        let pool = (1...5).map { makeWord("w-\($0)") }
        let pick1 = try #require(DailyWordSelector.selectDailyWord(from: pool, progressMap: [:], date: baseDate, calendar: utcCalendar))
        let pick2 = try #require(DailyWordSelector.selectDailyWord(from: pool.reversed(), progressMap: [:], date: baseDate, calendar: utcCalendar))
        #expect(pick1.id == pick2.id)

        let nextPick = try #require(DailyWordSelector.selectDailyWord(from: pool, progressMap: [:], date: baseDate, calendar: utcCalendar, offset: 1))
        #expect(nextPick.id != pick1.id)

        // 6. Empty pool safely returns nil
        #expect(DailyWordSelector.selectDailyWord(from: [], progressMap: [:], date: baseDate, calendar: utcCalendar) == nil)
    }

    @Test("小组件快照构建：准确汇总到期词、错词、今日学习数、连续打卡与每日一词")
    func snapshotBuilderAggregatesStudyStateAccurately() {
        let words = [makeWord("w-due"), makeWord("w-mistake"), makeWord("w-new")]
        let dueProgress = WordProgress(
            wordID: "w-due",
            language: .english,
            masteryLevel: 2,
            reviewCount: 2,
            lastReviewedAt: baseDate.addingTimeInterval(-86400),
            nextReviewDate: baseDate.addingTimeInterval(-600),
            lastRating: .known,
            isFavorite: true
        )
        let mistakeProgress = WordProgress(
            wordID: "w-mistake",
            language: .english,
            masteryLevel: 0,
            reviewCount: 1,
            lastReviewedAt: baseDate,
            nextReviewDate: baseDate,
            lastRating: .unknown
        )
        let otherLangDue = WordProgress(
            wordID: "ja-due",
            language: .japanese,
            masteryLevel: 1,
            reviewCount: 1,
            lastReviewedAt: baseDate.addingTimeInterval(-86400),
            nextReviewDate: baseDate.addingTimeInterval(-100),
            lastRating: .fuzzy
        )

        let events = [
            ReviewEvent(id: "e1", wordID: "w-mistake", language: .english, rating: .unknown, source: .quiz, reviewedAt: baseDate),
            ReviewEvent(id: "e2", wordID: "w-due", language: .english, rating: .known, source: .card, reviewedAt: baseDate.addingTimeInterval(-86400))
        ]

        let snapshot = WidgetSnapshotBuilder.build(
            language: .english,
            scopeTitle: "全部词书",
            scopedWords: words,
            allProgress: [dueProgress, mistakeProgress, otherLangDue],
            recentEvents: events,
            dailyGoal: 20,
            accentThemeRawValue: "ocean",
            hideDailyWordTranslation: true,
            now: baseDate,
            calendar: utcCalendar
        )

        #expect(snapshot.languageRawValue == TargetLanguage.english.rawValue)
        #expect(snapshot.dueCount == 2)
        #expect(snapshot.totalDueCount == 3)
        #expect(snapshot.mistakeCount == 1)
        #expect(snapshot.studiedToday == 1)
        #expect(snapshot.streakDays == 2)
        #expect(snapshot.hideDailyWordTranslation == true)
        #expect(snapshot.accentThemeRawValue == "ocean")
        #expect(snapshot.dailyWord != nil)
        #expect(snapshot.dailyWord?.id == "w-due" || snapshot.dailyWord?.id == "w-mistake")
    }

    @Test("小组件快照持久化：往返编码一致、损坏数据容错返回 nil、清除生效")
    func snapshotStoreRoundTripAndCorruptionResilience() throws {
        let suiteName = "com.tedji.Words-killer.tests.widget.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let snapshot = WidgetSnapshot.placeholder
        WidgetSnapshotStore.save(snapshot, to: defaults, reloadTimelines: false)

        let loaded = try #require(WidgetSnapshotStore.load(from: defaults))
        #expect(loaded.dayKey == snapshot.dayKey)
        #expect(loaded.dueCount == snapshot.dueCount)
        #expect(loaded.dailyWord == snapshot.dailyWord)
        #expect(loaded.hideDailyWordTranslation == snapshot.hideDailyWordTranslation)

        // Corrupted payload safely returns nil
        defaults.set(Data("not-json".utf8), forKey: WidgetSnapshotStore.snapshotStorageKey)
        #expect(WidgetSnapshotStore.load(from: defaults) == nil)

        // Clear removes stored payload
        WidgetSnapshotStore.save(snapshot, to: defaults, reloadTimelines: false)
        WidgetSnapshotStore.clear(in: defaults, reloadTimelines: false)
        #expect(WidgetSnapshotStore.load(from: defaults) == nil)
    }

    @Test("深度链接协议：全路由构造与解析一致，安全拒绝非法 URL")
    func deepLinkBuildsAndParsesAllSupportedRoutes() throws {
        #expect(AppDeepLink.parse(AppDeepLink.today.url) == .today)
        #expect(AppDeepLink.parse(AppDeepLink.mistakes.url) == .mistakes)
        #expect(AppDeepLink.parse(AppDeepLink.stats.url) == .stats)

        let customID = "custom-en-due diligence+1"
        #expect(AppDeepLink.parse(AppDeepLink.word(id: customID).url) == .word(id: customID))

        // Path-based fallback syntax
        let pathURL = try #require(URL(string: "wordskiller://word/en-beg-hello"))
        #expect(AppDeepLink.parse(pathURL) == .word(id: "en-beg-hello"))

        // Invalid inputs rejected cleanly
        #expect(AppDeepLink.parse(try #require(URL(string: "https://example.com/today"))) == nil)
        #expect(AppDeepLink.parse(try #require(URL(string: "wordskiller://unknown"))) == nil)
        #expect(AppDeepLink.parse(try #require(URL(string: "wordskiller://word"))) == nil)
        #expect(AppDeepLink.parse(try #require(URL(string: "wordskiller://word?id=%20%20"))) == nil)
    }

    @Test("全局路由器：处理深度链接后切换对应标签并写入待消费动作")
    func appRouterUpdatesTabAndPendingActions() {
        let router = AppRouter()

        #expect(router.handle(AppDeepLink.stats.url) == true)
        #expect(router.selectedTab == .stats)

        #expect(router.handle(AppDeepLink.word(id: "en-beg-water").url) == true)
        #expect(router.selectedTab == .wordbook)
        #expect(router.pendingWordDetailID == "en-beg-water")

        #expect(router.handle(AppDeepLink.mistakes.url) == true)
        #expect(router.selectedTab == .study)
        #expect(router.pendingStudyAction == .openMistakes)

        #expect(router.handle(AppDeepLink.today.url) == true)
        #expect(router.selectedTab == .study)
        #expect(router.pendingStudyAction == .openToday)

        let unknown = URL(string: "https://apple.com")!
        #expect(router.handle(unknown) == false)
        #expect(router.selectedTab == .study)
    }

    @Test("首页范围掌握度统计：区分已掌握、学习中与未学习，空词池安全返回 0")
    func studyScopeSummaryCountsMasteredLearningAndUnseen() {
        let empty = StudyScopeSummary.compute(words: [], progressMap: [:])
        #expect(empty.totalCount == 0)
        #expect(empty.masteredCount == 0)
        #expect(empty.learningCount == 0)
        #expect(empty.unseenCount == 0)
        #expect(empty.masteryRatio == 0)

        let words = [makeWord("m1"), makeWord("l1"), makeWord("fav-unseen"), makeWord("u1")]
        let progress: [String: WordProgress] = [
            "m1": WordProgress(wordID: "m1", language: .english, masteryLevel: 3, reviewCount: 2),
            "l1": WordProgress(wordID: "l1", language: .english, masteryLevel: 2, reviewCount: 1),
            "fav-unseen": WordProgress(wordID: "fav-unseen", language: .english, masteryLevel: 0, reviewCount: 0, isFavorite: true)
        ]

        let summary = StudyScopeSummary.compute(words: words, progressMap: progress)
        #expect(summary.totalCount == 4)
        #expect(summary.masteredCount == 1)
        #expect(summary.learningCount == 1)
        #expect(summary.unseenCount == 2)
        #expect(summary.masteryRatio == 0.25)
    }

    @Test("今日一词「换一个」：多词池内循环；单词池（如仅收藏 1 个）回退到全部范围，不会卡住")
    func dailyWordNextWordCyclesAndEscapesSingleWordPool() throws {
        let words = ["a", "b", "c", "d"].map { makeWord($0) }

        // Unseen pool of 4: cycles in id order and wraps around.
        #expect(DailyWordSelector.nextWord(after: "a", from: words, progressMap: [:], date: baseDate)?.id == "b")
        #expect(DailyWordSelector.nextWord(after: "d", from: words, progressMap: [:], date: baseDate)?.id == "a")

        // Starring one unseen word makes it the only member of the active pool.
        let starredOnly: [String: WordProgress] = [
            "c": WordProgress(wordID: "c", language: .english, masteryLevel: 0, reviewCount: 0, isFavorite: true)
        ]
        let today = try #require(DailyWordSelector.selectDailyWord(
            from: words, progressMap: starredOnly, date: baseDate, calendar: utcCalendar
        ))
        #expect(today.id == "c")
        let next = try #require(DailyWordSelector.nextWord(after: "c", from: words, progressMap: starredOnly, date: baseDate))
        #expect(next.id != "c")

        // A single-word scope has nothing else to show.
        #expect(DailyWordSelector.nextWord(after: "a", from: [words[0]], progressMap: [:], date: baseDate)?.id == "a")
        #expect(DailyWordSelector.nextWord(after: "a", from: [], progressMap: [:], date: baseDate) == nil)
    }

    @Test("今日一词候选：未学词按当前难度筛选，已学词跨难度保留，无匹配时回退全部范围")
    func dailyWordCandidatesFollowSelectedDifficulty() {
        let beginnerNew = makeWord("b-new", difficulty: .beginner)
        let advancedNew = makeWord("adv-new", difficulty: .advanced)
        let advancedStudied = makeWord("adv-studied", difficulty: .advanced)
        let words = [beginnerNew, advancedNew, advancedStudied]
        let progress: [String: WordProgress] = [
            advancedStudied.id: WordProgress(wordID: advancedStudied.id, language: .english, masteryLevel: 2, reviewCount: 1)
        ]

        let exact = DailyWordSelector.candidates(from: words, progressMap: progress, difficulty: .beginner, scope: .exact)
        #expect(Set(exact.map(\.id)) == [beginnerNew.id, advancedStudied.id])

        let upToAdvanced = DailyWordSelector.candidates(from: words, progressMap: progress, difficulty: .advanced, scope: .upTo)
        #expect(upToAdvanced.count == 3)

        let noMatch = DailyWordSelector.candidates(from: [advancedNew], progressMap: [:], difficulty: .beginner, scope: .exact)
        #expect(noMatch.map(\.id) == [advancedNew.id])
    }

    private func makeWord(_ id: String, difficulty: DifficultyLevel = .intermediate) -> WordItem {
        WordItem(
            id: id,
            language: .english,
            difficulty: difficulty,
            term: "term-\(id)",
            pronunciation: "/tɜːrm/",
            translation: "释义-\(id)",
            memoryCue: "记忆点",
            example: "Example for \(id)."
        )
    }
}
