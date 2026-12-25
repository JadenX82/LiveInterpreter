import SwiftUI
import WidgetKit

@main
struct LiveInterpreterWidgetBundle: WidgetBundle {
    var body: some Widget {
        TranslationLiveActivity()
        SubtitleWidget()
    }
}
