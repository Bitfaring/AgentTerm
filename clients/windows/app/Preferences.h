#pragma once
#include <map>
#include <optional>
#include <string>

#include "Reports.h"
#include "TabSplit.h"
#include "Terminal.h"

namespace agentterm {

/// How the window looks on this PC, kept from one start to the next.
struct Preferences {
    static constexpr int kSmallestFont = 9, kLargestFont = 24, kUsualFont = 14, kNarrowestList = 210, kWidestList = 380;

    /// Empty for the first of the usual ones that is installed.
    std::string font;
    int fontSize = kUsualFont;
    CursorStyle cursor = CursorStyle::Block;
    bool cursorBlinks = true;
    int scrollback = 20'000;
    bool showsFolders = true;
    int foldersWidth = 250;
    /// Closing the window leaves the app in the notification area.
    bool staysInTray = true;
    /// Whether Windows tells of an agent that is done or waits.
    bool notifies = true;
    /// The answer of the agent in front is read aloud as it is done.
    bool readsAnswers = false;
    /// The user asked not to be shown the onboarding again.
    bool hidesOnboarding = false;
    /// What may be sent to the developer, and the number the app is counted by.
    ReportingChoices reporting;
    std::string reportClient;
    /// What is on show of each project, by the computer's number and the project's folder.
    std::map<std::string, std::map<std::string, TabSplit>> splits;
    /// Where the window was, not maximized, in the screen's pixels.
    struct Place {
        int x = 0, y = 0, width = 0, height = 0;
        bool isMaximized = false;
    };
    std::optional<Place> place;
    /// The computer shown last: a `PairedHost`'s number, or empty for this PC.
    std::string host;

    static Preferences Load();
    void Save() const;
};

}
