#include "Preferences.h"

#include <algorithm>

#include "Files.h"
#include "Log.h"

namespace agentterm {

namespace {
// "window.json" is another build's.
std::filesystem::path File() { return StateDirectory() / "windows-app.json"; }
constexpr const char* kCursors[] = {"block", "underline", "bar"};
}

Preferences Preferences::Load() {
    Preferences kept;
    const auto text = ReadText(File());
    const auto json = text ? ParseJson(*text) : std::nullopt;
    if (!json) {
        if (text) SetAside(File());
        return kept;
    }
    try {
        kept.font = json->value("font", kept.font);
        kept.fontSize = std::clamp(json->value("fontSize", kept.fontSize), kSmallestFont, kLargestFont);
        const std::string cursor = json->value("cursor", std::string(kCursors[0]));
        for (int style = 0; style < 3; ++style)
            if (cursor == kCursors[style]) kept.cursor = CursorStyle(style);
        kept.cursorBlinks = json->value("cursorBlinks", kept.cursorBlinks);
        kept.scrollback = std::clamp(json->value("scrollback", kept.scrollback), 1'000, 100'000);
        kept.showsFolders = json->value("showsFolders", kept.showsFolders);
        kept.foldersWidth = std::clamp(json->value("foldersWidth", kept.foldersWidth), kNarrowestList, kWidestList);
        kept.staysInTray = json->value("staysInTray", kept.staysInTray);
        kept.notifies = json->value("notifies", kept.notifies);
        kept.readsAnswers = json->value("readsAnswers", kept.readsAnswers);
        kept.hidesOnboarding = json->value("hidesOnboarding", kept.hidesOnboarding);
        kept.reporting.usage = json->value("usageStatistics", kept.reporting.usage);
        kept.reporting.crashes = Optional<bool>(*json, "crashReports");
        kept.reportClient = json->value("reportClient", kept.reportClient);
        if (const auto splits = json->find("splits"); splits != json->end()) kept.splits = splits->get<decltype(kept.splits)>();
        kept.host = json->value("host", kept.host);
        if (const auto place = json->find("place"); place != json->end())
            kept.place = Place{place->at("x"), place->at("y"), place->at("width"), place->at("height"), place->value("isMaximized", false)};
    } catch (const std::exception&) {
        Log("some of the window's settings could not be read");
    }
    return kept;
}

void Preferences::Save() const {
    Json json = {{"font", font}, {"fontSize", fontSize}, {"cursor", kCursors[int(cursor)]}, {"cursorBlinks", cursorBlinks}, {"scrollback", scrollback}, {"showsFolders", showsFolders},
        {"foldersWidth", foldersWidth}, {"host", host}, {"staysInTray", staysInTray}, {"notifies", notifies}, {"readsAnswers", readsAnswers}, {"hidesOnboarding", hidesOnboarding}, {"splits", splits}, {"usageStatistics", reporting.usage}};
    if (reporting.crashes) json["crashReports"] = *reporting.crashes;
    if (!reportClient.empty()) json["reportClient"] = reportClient;
    if (place) json["place"] = {{"x", place->x}, {"y", place->y}, {"width", place->width}, {"height", place->height}, {"isMaximized", place->isMaximized}};
    if (!WriteText(File(), Dump(json, 2))) Log("the window's settings could not be written");
}

}
