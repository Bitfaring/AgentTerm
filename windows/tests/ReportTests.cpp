#include <windows.h>

#include <regex>

#include "CrashNote.h"
#include "Files.h"
#include "Json.h"
#include "Programs.h"
#include "Reports.h"
#include "Test.h"
#include "Text.h"

using namespace agentterm;

namespace {

struct Told {
    std::vector<Json> all;
    Reports::Send Send() {
        return [this](const std::string& json) { all.push_back(*ParseJson(json)); };
    }
};

/// Runs this program so that it crashes, and gives what it noted.
std::optional<CrashNote> NoteOf(const std::wstring& how) {
    const auto file = std::filesystem::temp_directory_path() / ("agentterm-crash-" + std::to_string(GetCurrentProcessId()) + ".txt");
    wchar_t program[1024];
    GetModuleFileNameW(nullptr, program, DWORD(std::size(program)));
    std::wstring command = CommandLine(program, {L"--crash", how, file.wstring()});
    STARTUPINFOW with{sizeof with};
    PROCESS_INFORMATION made{};
    if (!CreateProcessW(program, command.data(), nullptr, nullptr, FALSE, CREATE_NO_WINDOW, nullptr, nullptr, &with, &made)) return std::nullopt;
    const OwnedHandle process(made.hProcess), thread(made.hThread);
    WaitForSingleObject(process.Get(), 30'000);
    auto note = CrashNote::Take(file);
    CHECK(!CrashNote::Take(file));
    return note;
}

}

TEST(NothingIsReportedBeforeTheQuestionIsAnswered) {
    Told told;
    Reports reports(told.Send());
    CHECK(reports.ShouldAsk());
    reports.Record(ReportedEvent::AppOpen());
    reports.HostDied();
    reports.Crashed("c0000005", "1a", "0.17.0");
    CHECK(told.all.empty());
    CHECK(reports.Client().empty());
}

TEST(EachKindOfReportHasItsOwnSwitch) {
    Told told;
    Reports reports(told.Send(), {.usage = true, .crashes = false});
    CHECK(!reports.ShouldAsk());
    reports.HostDied();
    reports.Crashed("c0000005", "1a", "0.17.0");
    CHECK(told.all.empty());
    reports.Record(ReportedEvent::AgentStarted("claude"));
    CHECK_EQUAL(told.all.size(), size_t(1));

    reports.SetChoices({.usage = false, .crashes = true});
    CHECK(reports.Client().empty());
    reports.Record(ReportedEvent::AppOpen());
    CHECK_EQUAL(told.all.size(), size_t(1));
    reports.HostDied();
    CHECK_EQUAL(told.all.size(), size_t(2));
    CHECK_EQUAL(told.all[1]["events"][0]["name"].get<std::string>(), "app_problem");
}

TEST(AReportCarriesWhatTheRelayTakes) {
    Told told;
    Reports reports(told.Send(), {.usage = true, .crashes = true});
    reports.Record(ReportedEvent::AgentStarted("codex"));
    reports.Record(ReportedEvent::PairDeviceOpened("needsLogin"));
    reports.Crashed("c0000005", "1a2b.3c", "0.16.9");
    const Json& first = told.all.at(0);
    const std::string client = first["client"];
    CHECK(std::regex_match(client, std::regex("[0-9a-f-]{36}")));
    CHECK(std::regex_match(first["system"].get<std::string>(), std::regex(R"(\d+\.\d+\.\d+)")));
    CHECK(first["session"].get<int64_t>() > 0);
    CHECK_EQUAL(Dump(first["events"][0]["params"]), R"({"agent":"codex"})");
    CHECK(first["events"][0]["after"].get<int64_t>() >= 1);
    CHECK_EQUAL(Dump(told.all.at(1)["events"][0]["params"]), R"({"tailscale":"signed_out"})");
    CHECK_EQUAL(told.all.at(1)["client"].get<std::string>(), client);
    // The crash was the release's before, and is not counted with the rest.
    CHECK_EQUAL(told.all.at(2)["version"].get<std::string>(), "0.16.9");
    CHECK(told.all.at(2)["client"].get<std::string>() != client);
}

TEST(AProgramOfTheUsersIsReportedAsAShell) {
    CHECK_EQUAL(ReportedEvent::AgentStarted("C:/Users/me/secret.cmd").params[0].second, "shell");
    CHECK_EQUAL(ReportedEvent::AgentStarted(std::nullopt).params[0].second, "shell");
}

TEST(ABuildWithoutAServiceReportsNothing) {
    Reports reports(nullptr, {.usage = true, .crashes = true});
    CHECK(!reports.IsAvailable() && !reports.ShouldAsk());
    reports.Record(ReportedEvent::AppOpen());
    reports.HostDied();
    CHECK(reports.Client().empty());
}

// AddressSanitizer takes a crash for itself, and tells of it instead.
#ifndef __SANITIZE_ADDRESS__
TEST(WhereItCrashedIsNoted) {
    const std::regex places("[0-9a-f]{1,8}(\\.[0-9a-f]{1,8})*");
    for (const auto& [how, code] : {std::pair(L"memory", "c0000005"), std::pair(L"terminate", "40000015"), std::pair(L"throw", "e06d7363")}) {
        const auto note = NoteOf(how);
        CHECK(note.has_value());
        if (!note) continue;
        CHECK_EQUAL(note->code, code);
        CHECK(std::regex_match(note->where, places));
        // What called it is there too, not only where it stopped.
        CHECK(note->where.find('.') != std::string::npos);
    }
}
#endif
