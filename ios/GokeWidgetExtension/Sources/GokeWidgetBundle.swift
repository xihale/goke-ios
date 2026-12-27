import SwiftUI
import WidgetKit

/// Entry point registering all Goke Home Screen / Lock Screen widgets,
/// the iOS 18 Control Center quick-capture button, and the class Live Activity.
@main
enum GokeWidgetBundleEntry {
    static func main() {
        if #available(iOS 18.0, *) {
            GokeWidgetBundleIOS18.main()
        } else {
            GokeWidgetBundle.main()
        }
    }
}

@available(iOS 18.0, *)
struct GokeWidgetBundleIOS18: WidgetBundle {
    var body: some Widget {
        TodayOverviewWidget()
        NextClassWidget()
        WeeklyTimetableWidget()
        TodoChecklistWidget()
        ExamCountdownWidget()
        MilestoneCountdownWidget()
        HotWaterWidget()
        QuickAddControlWidget()
        GokeClassLiveActivitySupplemental()
        GokeFocusLiveActivity()
    }
}

struct GokeWidgetBundle: WidgetBundle {
    var body: some Widget {
        TodayOverviewWidget()
        NextClassWidget()
        WeeklyTimetableWidget()
        TodoChecklistWidget()
        ExamCountdownWidget()
        MilestoneCountdownWidget()
        HotWaterWidget()
        GokeClassLiveActivity()
        GokeFocusLiveActivity()
    }
}
