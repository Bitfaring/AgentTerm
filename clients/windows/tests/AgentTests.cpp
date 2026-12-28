#include "Agents.h"
#include "Protocol.h"
#include "TabSplit.h"
#include "Test.h"

using namespace agentterm;

namespace {

using Members = TabSplit::Members;
constexpr SplitPart kMain = SplitPart::Main, kRight = SplitPart::Right, kBelow = SplitPart::Below;

/// "a|b|c": what the left, the right and the one below show.
std::string ShownIn(const TabSplit& split, const Members& members) {
    return split.Tab(kMain, members) + "|" + split.Tab(kRight, members) + "|" + split.Tab(kBelow, members);
}

AgentNotice Told(uint64_t id, SessionId session, bool isWaiting = false) {
    return {id, session, "one", "C:/", isWaiting ? AgentState::Permission({"May I?", {}}) : AgentState::Done("Said.")};
}

}

// The cases of clients/Tests/AgentTermProtocolTests/TabSplitTests.swift, SPLIT-2 to SPLIT-10.

TEST(TheLeftsTabMovedAwayLeavesItAnother) {
    for (const std::string initial : {"a", ""}) {
        TabSplit split(initial);
        CHECK(split.Show("a", kRight, {"a", "b"}));
        CHECK_EQUAL(ShownIn(split, {"a", "b"}), "b|a|");
        CHECK_EQUAL(split.FocusedTab({"a", "b"}), "a");
    }
    TabSplit split("a", "b");
    CHECK(split.Show("a", kBelow, {"a", "b", "c"}));
    CHECK_EQUAL(ShownIn(split, {"a", "b", "c"}), "c|b|a");
    TabSplit alone("a");
    CHECK(!alone.Show("a", kRight, {"a"}));
    CHECK(alone == TabSplit("a"));
    TabSplit both("a", "b");
    CHECK(!both.Show("a", kBelow, {"a", "b"}));
    CHECK(both == TabSplit("a", "b"));
}

TEST(ATabIsNeverShownTwice) {
    TabSplit split("a", "b", "c");
    CHECK(split.Show("a", kRight, {"a", "b", "c"}));
    CHECK_EQUAL(ShownIn(split, {"a", "b", "c"}), "b|a|c");
    split = TabSplit("a", "", "b");
    CHECK(split.Show("b", kRight, {"a", "b"}));
    CHECK_EQUAL(ShownIn(split, {"a", "b"}), "a|b|");
}

TEST(ATabPickedIsShownWhereTheKeyboardIs) {
    const Members members = {"a", "b", "c", "d"};
    TabSplit split;
    split.Place("b", members);
    CHECK_EQUAL(ShownIn(split, members), "b||");
    CHECK_EQUAL(split.TurnOn(kRight, members, 1), "a");
    CHECK(split.FocusedPart(members) == kRight);
    split.Place("b", members);
    CHECK(split.FocusedPart(members) == kMain);
    CHECK_EQUAL(ShownIn(split, members), "b|a|");
    split.Place("d", members);
    CHECK_EQUAL(ShownIn(split, members), "d|a|");
    split.Focus(kRight);
    split.Place("c", members);
    CHECK_EQUAL(ShownIn(split, members), "d|c|");
    CHECK_EQUAL(split.FocusedTab(members), "c");
}

TEST(APartClosesWithItsTab) {
    TabSplit off("a", "b");
    off.Focus(kRight);
    off.TurnOff(kRight);
    CHECK_EQUAL(ShownIn(off, {"a", "b"}), "a||");
    off.TurnOff(kMain);
    CHECK_EQUAL(ShownIn(off, {"a", "b"}), "a||");
    TabSplit split("c");
    split.Tidy({"a", "b", "d"}, "b");
    CHECK_EQUAL(ShownIn(split, {"a", "b", "d"}), "b||");
    split = TabSplit("a", "b", "c");
    split.Focus(kBelow);
    split.Tidy({"a", "b"}, "b");
    CHECK_EQUAL(ShownIn(split, {"a", "b"}), "a|b|");
    CHECK_EQUAL(split.FocusedTab({"a", "b"}), "a");
    split = TabSplit("c", "b");
    split.Tidy({"a", "b"}, "b");
    CHECK_EQUAL(ShownIn(split, {"a", "b"}), "a|b|");
    split.Tidy({});
    CHECK_EQUAL(split.FocusedTab({}), "");
    split = TabSplit("a", "b", "c");
    split.Tidy({"b", "c"}, "b");
    CHECK_EQUAL(ShownIn(split, {"b", "c"}), "b||c");
}

TEST(EachPartWaitsForAShellOfItsOwn) {
    TabSplit split("a");
    CHECK_EQUAL(split.TurnOn(kRight, {"a"}, 1), "");
    CHECK_EQUAL(split.TurnOn(kBelow, {"a"}, 2), "");
    CHECK(split.Launched(1, "b"));
    split.Place("b", {"a", "b"});
    CHECK(split.FocusedPart({"a", "b"}) == kRight);
    CHECK(split.Launched(2, "c"));
    split.Tidy({"a", "b", "c"});
    CHECK_EQUAL(ShownIn(split, {"a", "b", "c"}), "a|b|c");
    CHECK(split.Waits().empty());
}

TEST(AWaitingPartTakesOnlyItsOwnShell) {
    TabSplit split("a");
    split.TurnOn(kRight, {"a"}, 7);
    CHECK(!split.Launched(8, "x"));
    split.Tidy({"a", "x"});
    CHECK_EQUAL(ShownIn(split, {"a", "x"}), "a||");
    CHECK_EQUAL(split.Waits().size(), size_t(1));
    split.StopWaiting(9);
    CHECK(split.Launched(7, "b"));
    split.Tidy({"a", "x"});
    CHECK(split.Waits().empty());
    split.TurnOn(kRight, {"a"}, 10);
    split.TurnOff(kRight);
    CHECK(!split.Launched(10, "b"));
    split.TurnOn(kRight, {"a"}, 11);
    split.StopWaiting(11);
    CHECK(split.Waits().empty());
}

TEST(TheSplitSurvivesBeingSaved) {
    TabSplit split("a", "b");
    split.Focus(kRight);
    split.SetAcross(0.02);
    split.SetDown(0.7);
    const TabSplit kept = split;
    CHECK_EQUAL(kept.Across(), 0.15);
    split.TurnOn(kBelow, {"a", "b"}, 1);
    CHECK(Json(split).get<TabSplit>() == kept);
}

TEST(AgentStatesAreWrittenAsSwiftReadsThem) {
    CHECK_EQUAL(Dump(Json(AgentState::Working(5))), R"({"working":{"since":5.0}})");
    CHECK_EQUAL(Dump(Json(AgentState::Done(std::nullopt))), R"({"done":{}})");
    CHECK_EQUAL(Dump(Json(AgentState::Permission({"Run ls", {"Allow", "Deny"}}))), R"({"waitingForPermission":{"_0":{"choices":["Allow","Deny"],"text":"Run ls"}}})");
    for (const AgentState& state : {AgentState::Working(5), AgentState::Permission({"a", {}}), AgentState::Asking({"b", {"c"}}), AgentState::Done("said")}) CHECK(Json(state).get<AgentState>() == state);
    CHECK_EQUAL(AgentState::Asking({"Which?", {"A", "B"}}).Help(), "Waiting for an answer: Which?\nA · B");
}

TEST(UsageIsSaidAsTheOtherAppsSayIt) {
    CHECK_EQUAL(ShortTokens(850), "850");
    CHECK_EQUAL(ShortTokens(1500), "1.5K");
    CHECK_EQUAL(ShortTokens(236'400), "236K");
    CHECK_EQUAL(ShortTokens(1'000'000), "1.0M");
    CHECK_EQUAL((UsageLimit{300, 0, {}}.Label()), "5h");
    CHECK_EQUAL((UsageLimit{10080, 0, {}}.Label()), "Week");
    CHECK_EQUAL((UsageLimit{4320, 0, {}}.Label()), "3d");
    CHECK_EQUAL(ShortReset(1000, 1000), "now");
    CHECK_EQUAL(ShortReset(1030, 1000), "in 1m");
    CHECK_EQUAL(ShortReset(1000 + 16'020, 1000), "in 4h 27m");
    const auto usage = Json::parse(R"({"limits":[{"windowMinutes":300,"usedPercent":12.4,"resetsAt":7}],"model":"Fable 5.2","contextTokens":50000,"contextWindow":1000000,"effort":"high"})").get<SessionUsage>();
    CHECK_EQUAL(usage.ModelLine("Claude Code"), "Fable 5.2 · high");
    CHECK_EQUAL(*usage.ContextFraction(), 0.05);
    CHECK(Json(usage).get<SessionUsage>() == usage);
    const auto account = Json::parse(R"({"agent":"claude","showsRemaining":true,"groups":[{"limits":[{"id":"5h","title":"5h limit","shortTitle":"5h","usedPercent":12}]}],"notes":[],"fetchedAt":1})").get<AccountUsage>();
    CHECK_EQUAL(account.PercentText(account.groups[0].limits[0]), "88% left");
    CHECK(Json(account).get<AccountUsage>() == account);
}

TEST(NoticesGoByThemselvesUnlessTheirAgentWaits) {
    FloatingNotices notices;
    notices.Show(Told(1, 1), 100);
    notices.Show(Told(2, 2, true), 101);
    CHECK_EQUAL(notices.All().front().notice.id, uint64_t(2));
    CHECK(!notices.Expire(109));
    notices.Hover(1, true, 109);
    CHECK(!notices.Expire(200));
    notices.Hover(1, false, 200);
    CHECK(!notices.Expire(209));
    CHECK(notices.Expire(210));
    CHECK_EQUAL(notices.All().size(), size_t(1));
    // Another of the same session takes its place.
    notices.Show(Told(3, 2), 210);
    CHECK_EQUAL(notices.All().size(), size_t(1));
    notices.Clear();
    for (uint64_t id = 1; id <= 10; ++id) notices.Show(Told(id, SessionId(id), id != 5), 300);
    notices.Show(Told(11, 11), 300);
    CHECK_EQUAL(notices.All().size(), size_t(10));
    notices.Keep([](const AgentNotice& notice) { return notice.id != 5; });
    CHECK_EQUAL(notices.All().size(), size_t(10));
    notices.Remove(11);
    CHECK_EQUAL(notices.All().size(), size_t(9));
}

TEST(NoticesSayTheEndOfWhatWasSaid) {
    const auto notice = AgentNotice::Of(Json::parse(R"({"id":9,"at":1,"session":4,"name":"one","folder":"C:/a","kind":{"agent":{"_0":{"done":{"said":"x"}}}}})"));
    CHECK(notice && notice->session == 4);
    CHECK_EQUAL(notice->Why(), "is done");
    CHECK(!AgentNotice::Of(Json::parse(R"({"id":9,"at":1,"name":"","folder":"","kind":{"failure":{"_0":{}}}})")));
    AgentNotice longer = *notice;
    longer.state.said = std::string(400, 'a') + "ế";
    CHECK_EQUAL(longer.Detail(), std::string(299, 'a') + "ế");
}

TEST(SessionsKeepWhatTheirAgentsSay) {
    const auto info = Json::parse(R"({"id":4,"title":"Claude Code","cwd":"/a","size":{"cols":80,"rows":24},"createdAt":1,"agent":"claude","state":{"done":{}},"link":{"hooks":true},"usage":{"limits":[]},"stateNote":"n"})").get<SessionInfo>();
    CHECK(info.state && info.state->kind == AgentState::Kind::Done);
    CHECK(info.link && info.link->hooks == true);
    CHECK(info.usage && info.usage->IsEmpty());
    CHECK(!info.IsBusy());
    CHECK(Json(info).get<SessionInfo>() == info);
}
