import SwiftUI
import WidgetKit

/// Entry point registering all Goke Home Screen / Lock Screen widgets,
/// the iOS 18 Control Center quick-capture button, and the class Live Activity.
@main
struct GokeWidgetBundleLauncher {
    static func main() {
        if #available(iOS 18.0, *) {
            GokeWidgetBundleIOS18.main()
        } else {
            GokeWidgetBundleLegacy.main()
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
        HotWaterWidget()
        QuickAddControlWidget()
        GokeClassLiveActivitySupplemental()
    }
}

struct GokeWidgetBundleLegacy: WidgetBundle {
    var body: some Widget {
        TodayOverviewWidget()
        NextClassWidget()
        WeeklyTimetableWidget()
        TodoChecklistWidget()
        HotWaterWidget()
        GokeClassLiveActivity()
    }
}
