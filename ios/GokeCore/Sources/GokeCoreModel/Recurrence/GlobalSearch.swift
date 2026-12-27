import Foundation

/// Cross-entity global search category filter.
public enum GlobalSearchCategory: String, CaseIterable, Identifiable, Hashable, Sendable {
    case all
    case courses
    case exams
    case events
    case todos

    public var id: String { rawValue }
}

/// Underlying domain entity kind for routing a search hit to its native destination.
public enum GlobalSearchEntityKind: String, Hashable, Sendable {
    case course
    case event
    case task
}

/// Single cross-entity search match with deterministic relevance score.
public struct GlobalSearchHit: Identifiable, Hashable, Sendable {
    public let id: String
    public let category: GlobalSearchCategory
    public let entityKind: GlobalSearchEntityKind
    public let title: String
    public let subtitle: String
    public let score: Int
    public let course: Course?
    public let event: Event?
    public let task: GokeTask?
    public let eventDate: LocalDate?
    public let semesterId: String?

    public init(
        id: String,
        category: GlobalSearchCategory,
        entityKind: GlobalSearchEntityKind,
        title: String,
        subtitle: String,
        score: Int,
        course: Course? = nil,
        event: Event? = nil,
        task: GokeTask? = nil,
        eventDate: LocalDate? = nil,
        semesterId: String? = nil
    ) {
        self.id = id
        self.category = category
        self.entityKind = entityKind
        self.title = title
        self.subtitle = subtitle
        self.score = score
        self.course = course
        self.event = event
        self.task = task
        self.eventDate = eventDate
        self.semesterId = semesterId
    }
}

/// Grouped cross-entity search results ordered Courses -> Exams -> Events -> Todos.
public struct GlobalSearchResult: Hashable, Sendable {
    public let query: String
    public let category: GlobalSearchCategory
    public let courses: [GlobalSearchHit]
    public let exams: [GlobalSearchHit]
    public let events: [GlobalSearchHit]
    public let todos: [GlobalSearchHit]

    public init(
        query: String,
        category: GlobalSearchCategory,
        courses: [GlobalSearchHit] = [],
        exams: [GlobalSearchHit] = [],
        events: [GlobalSearchHit] = [],
        todos: [GlobalSearchHit] = []
    ) {
        self.query = query
        self.category = category
        self.courses = courses
        self.exams = exams
        self.events = events
        self.todos = todos
    }

    public var totalCount: Int {
        courses.count + exams.count + events.count + todos.count
    }

    public var isEmpty: Bool {
        totalCount == 0
    }

    public var allHits: [GlobalSearchHit] {
        var result: [GlobalSearchHit] = []
        result.reserveCapacity(totalCount)
        result.append(contentsOf: courses)
        result.append(contentsOf: exams)
        result.append(contentsOf: events)
        result.append(contentsOf: todos)
        return result
    }
}

/// Pure in-memory cross-entity search engine over `AppSnapshot.live()`.
///
/// Reuses `TodoSearch.parse(_:)` for `#list`, `@tag`, and `!priority` task filters while matching
/// plain keywords across Courses, Exams, Events, and Todos with deterministic relevance ranking.
public enum GlobalSearch {
    public static func search(
        snapshot: AppSnapshot,
        query rawQuery: String,
        category: GlobalSearchCategory = .all
    ) -> GlobalSearchResult {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsed = TodoSearch.parse(trimmed)
        if parsed.isEmpty {
            return GlobalSearchResult(query: trimmed, category: category)
        }

        let live = snapshot.live()
        let hasStructuredTaskFilters =
            !parsed.lists.isEmpty || !parsed.tags.isEmpty || parsed.priority != nil
        let fullWordsQuery = parsed.words.joined(separator: " ")

        var coursesById: [String: Course] = Dictionary(minimumCapacity: live.courses.count)
        for course in live.courses {
            coursesById[course.id] = course
        }
        var listsById: [String: TaskList] = Dictionary(minimumCapacity: live.lists.count)
        for list in live.lists {
            listsById[list.id] = list
        }
        var subtasksByParent: [String: [GokeTask]] = [:]
        for task in live.tasks {
            if let parentId = task.parentId {
                subtasksByParent[parentId, default: []].append(task)
            }
        }

        var courseHits: [GlobalSearchHit] = []
        var examHits: [GlobalSearchHit] = []
        var eventHits: [GlobalSearchHit] = []
        var todoHits: [GlobalSearchHit] = []

        if !hasStructuredTaskFilters
            && (category == .all || category == .courses || category == .exams)
        {
            for course in live.courses {
                let targetCat: GlobalSearchCategory = course.isExam ? .exams : .courses
                if category != .all && category != targetCat { continue }
                guard let score = scoreCourse(course, words: parsed.words, fullWordsQuery: fullWordsQuery) else {
                    continue
                }
                let subtitle = [course.teacher, course.room]
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " · ")
                let hit = GlobalSearchHit(
                    id: course.id,
                    category: targetCat,
                    entityKind: .course,
                    title: course.name,
                    subtitle: subtitle,
                    score: score,
                    course: course,
                    semesterId: course.semesterId
                )
                if targetCat == .exams {
                    examHits.append(hit)
                } else {
                    courseHits.append(hit)
                }
            }
        }

        if !hasStructuredTaskFilters
            && (category == .all || category == .events || category == .exams)
        {
            for event in live.events {
                let targetCat: GlobalSearchCategory = event.isExam ? .exams : .events
                if category != .all && category != targetCat { continue }
                guard let score = scoreEvent(event, words: parsed.words, fullWordsQuery: fullWordsQuery) else {
                    continue
                }
                let subtitle = [event.location, event.category]
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " · ")
                let hit = GlobalSearchHit(
                    id: event.id,
                    category: targetCat,
                    entityKind: .event,
                    title: event.title,
                    subtitle: subtitle,
                    score: score,
                    event: event,
                    eventDate: event.start.date
                )
                if targetCat == .exams {
                    examHits.append(hit)
                } else {
                    eventHits.append(hit)
                }
            }
        }

        if category == .all || category == .todos || category == .exams {
            for task in live.tasks where task.parentId == nil {
                let targetCat: GlobalSearchCategory = task.isExam ? .exams : .todos
                if category != .all && category != targetCat { continue }
                let subs = subtasksByParent[task.id] ?? []
                let listName = task.listId.flatMap { listsById[$0]?.name }
                let linkedCourseName = task.courseId.flatMap { coursesById[$0]?.name }
                guard
                    let score = scoreTask(
                        task,
                        subtasks: subs,
                        listName: listName,
                        linkedCourseName: linkedCourseName,
                        query: parsed,
                        fullWordsQuery: fullWordsQuery
                    )
                else {
                    continue
                }
                let subtitle = buildTaskSubtitle(
                    task: task,
                    listName: listName,
                    linkedCourseName: linkedCourseName
                )
                let hit = GlobalSearchHit(
                    id: task.id,
                    category: targetCat,
                    entityKind: .task,
                    title: task.title,
                    subtitle: subtitle,
                    score: score,
                    task: task
                )
                if targetCat == .exams {
                    examHits.append(hit)
                } else {
                    todoHits.append(hit)
                }
            }
        }

        courseHits.sort(by: compareHits)
        examHits.sort(by: compareHits)
        eventHits.sort(by: compareHits)
        todoHits.sort(by: compareHits)

        return GlobalSearchResult(
            query: trimmed,
            category: category,
            courses: courseHits,
            exams: examHits,
            events: eventHits,
            todos: todoHits
        )
    }

    private static func compareHits(_ lhs: GlobalSearchHit, _ rhs: GlobalSearchHit) -> Bool {
        if lhs.score != rhs.score {
            return lhs.score > rhs.score
        }
        let lhsTitle = lhs.title.lowercased()
        let rhsTitle = rhs.title.lowercased()
        if lhsTitle != rhsTitle {
            return lhsTitle < rhsTitle
        }
        return lhs.id < rhs.id
    }

    private static func scoreCourse(
        _ course: Course,
        words: [String],
        fullWordsQuery: String
    ) -> Int? {
        guard !words.isEmpty else { return nil }
        let name = course.name.lowercased()
        let teacher = course.teacher.lowercased()
        let room = course.room.lowercased()
        let note = course.note.lowercased()

        var score = (!fullWordsQuery.isEmpty && name == fullWordsQuery) ? 100 : 0
        for word in words {
            if name == word {
                score += 100
            } else if name.hasPrefix(word) {
                score += 60
            } else if name.contains(word) {
                score += 40
            } else if teacher.contains(word) || room.contains(word) {
                score += 20
            } else if note.contains(word) {
                score += 10
            } else {
                return nil
            }
        }
        return score
    }

    private static func scoreEvent(
        _ event: Event,
        words: [String],
        fullWordsQuery: String
    ) -> Int? {
        guard !words.isEmpty else { return nil }
        let title = event.title.lowercased()
        let location = event.location.lowercased()
        let category = event.category.lowercased()
        let note = event.note.lowercased()

        var score = (!fullWordsQuery.isEmpty && title == fullWordsQuery) ? 100 : 0
        for word in words {
            if title == word {
                score += 100
            } else if title.hasPrefix(word) {
                score += 60
            } else if title.contains(word) {
                score += 40
            } else if location.contains(word) || category.contains(word) {
                score += 20
            } else if note.contains(word) {
                score += 10
            } else {
                return nil
            }
        }
        return score
    }

    private static func scoreTask(
        _ task: GokeTask,
        subtasks: [GokeTask],
        listName: String?,
        linkedCourseName: String?,
        query: TodoQuery,
        fullWordsQuery: String
    ) -> Int? {
        let lowerList = listName?.lowercased()
        if !query.lists.isEmpty {
            if query.lists.contains(where: { lowerList?.contains($0) != true }) {
                return nil
            }
        }
        let lowerTags = task.tags.map { $0.lowercased() }
        if !query.tags.isEmpty {
            for tag in query.tags where !lowerTags.contains(where: { $0.contains(tag) }) {
                return nil
            }
        }
        if let priority = query.priority, task.priority != priority {
            return nil
        }

        let title = task.title.lowercased()
        let note = task.note.lowercased()
        let courseLower = linkedCourseName?.lowercased() ?? ""
        let parcelFields: [String] = [
            task.extra["code"],
            task.extra["pickupCode"],
            task.extra["place"],
            task.extra["pickupPlace"],
            task.extra["company"],
            task.extra["location"],
        ].compactMap { $0?.lowercased() }
        let subTitles = subtasks.map { $0.title.lowercased() }

        var score = task.done ? 0 : 5
        if !query.lists.isEmpty { score += 20 }
        if !query.tags.isEmpty { score += 20 }
        if query.priority != nil { score += 20 }
        if !fullWordsQuery.isEmpty && title == fullWordsQuery {
            score += 100
        }

        for word in query.words {
            if title == word {
                score += 100
            } else if title.hasPrefix(word) {
                score += 60
            } else if title.contains(word) {
                score += 40
            } else if courseLower.contains(word)
                || (lowerList?.contains(word) == true)
                || lowerTags.contains(where: { $0.contains(word) })
                || parcelFields.contains(where: { $0.contains(word) })
            {
                score += 20
            } else if subTitles.contains(where: { $0.contains(word) }) {
                score += 15
            } else if note.contains(word) {
                score += 10
            } else {
                return nil
            }
        }
        return score
    }

    private static func buildTaskSubtitle(
        task: GokeTask,
        listName: String?,
        linkedCourseName: String?
    ) -> String {
        let rawParts: [String?] = [
            linkedCourseName,
            listName,
            task.extra["location"],
            task.extra["code"] ?? task.extra["pickupCode"],
            task.extra["place"] ?? task.extra["pickupPlace"],
        ]
        var seen: Set<String> = []
        var parts: [String] = []
        for raw in rawParts {
            guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
                continue
            }
            if seen.insert(trimmed).inserted {
                parts.append(trimmed)
            }
        }
        return parts.joined(separator: " · ")
    }
}
