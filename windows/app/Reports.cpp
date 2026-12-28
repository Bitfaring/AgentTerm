#include "Reports.h"

#include <windows.h>

#include <algorithm>
#include <ctime>

#include "Channel.h"
#include "Crypto.h"
#include "Files.h"
#include "Http.h"
#include "Log.h"
#include "Loop.h"
#include "Text.h"

namespace agentterm {

namespace {

/// "0f8fad5b-d9cb-469f-a165-70867728950e": by chance, and of nothing on this PC.
std::string AnyNumber() {
    const std::string hex = ToHex(RandomBytes(16));
    return hex.substr(0, 8) + "-" + hex.substr(8, 4) + "-" + hex.substr(12, 4) + "-" + hex.substr(16, 4) + "-" + hex.substr(20);
}

/// "10.0.26300". `GetVersionEx` tells an older one to programs it does not know.
std::string WindowsVersion() {
    using Tell = LONG(WINAPI*)(OSVERSIONINFOW*);
    OSVERSIONINFOW version{sizeof version};
    const HMODULE module = GetModuleHandleW(L"ntdll.dll");
    if (const auto tell = module ? reinterpret_cast<Tell>(reinterpret_cast<void*>(GetProcAddress(module, "RtlGetVersion"))) : nullptr) tell(&version);
    return std::to_string(version.dwMajorVersion) + "." + std::to_string(version.dwMinorVersion) + "." + std::to_string(version.dwBuildNumber);
}

/// Its thread ends with it, and what is under way: an app that is closed waits for no report.
struct Sender {
    HttpClient client;
    Loop loop{"reports"};
    ~Sender() { client.Stop(); }
};

}

ReportedEvent ReportedEvent::AgentStarted(const std::optional<std::string>& agent) {
    for (const char* known : {"claude", "codex", "agy", "copilot"})
        if (agent == known) return {"agent_started", {{"agent", known}}};
    return {"agent_started", {{"agent", "shell"}}};
}

ReportedEvent ReportedEvent::PairDeviceOpened(const std::string& readiness) {
    const char* word = readiness == "ready" ? "ready" : readiness == "notInstalled" ? "not_installed" : readiness == "needsLogin" ? "signed_out" : "not_connected";
    return {"pair_device_opened", {{"tailscale", word}}};
}

std::optional<std::string> Reports::ServiceOfThisBuild() {
    if constexpr (channel::kIsRelease) {
#ifdef AGENTTERM_REPORTS
        // One with a state folder of its own is a trial or a test: nothing of it leaves this PC.
        if (!Variable("AGENTTERM_STATE_DIR")) return std::string(channel::kRelay);
#endif
        return std::nullopt;
    } else {
        const auto own = Variable("AGENTTERM_REPORTS_SERVICE");
        return own && own->starts_with("http://127.0.0.1:") ? own : std::nullopt;
    }
}

Reports::Send Reports::To(const std::string& service) {
    const auto sender = std::make_shared<Sender>();
    // Not held by what is posted: it would then be ended on its own thread.
    return [sender, service](const std::string& json) {
        sender->loop.Post([client = &sender->client, service, json] {
            const HttpAnswer answer = client->PostJson(service + "/v1/report", json);
            // Lost, and not tried again: a count is not worth a queue of them on the user's disk.
            if (answer.status != 200) Log("a report could not be sent: " + (answer.status ? "HTTP " + std::to_string(answer.status) : answer.body));
        });
    };
}

Reports::Reports(Send send, ReportingChoices choices) : send_(std::move(send)), choices_(choices), session_(std::time(nullptr)), toldAt_(GetTickCount64()) {}

void Reports::Post(const std::string& client, const ReportedEvent& event, const std::string& release) {
    const uint64_t now = GetTickCount64();
    Json params = Json::object();
    for (const auto& [name, value] : event.params) params[name] = value;
    const Json one = {{"name", event.name}, {"params", params}, {"after", std::max<uint64_t>(1, now - std::exchange(toldAt_, now))}};
    send_(Dump({{"client", client}, {"session", session_}, {"version", release}, {"system", WindowsVersion()}, {"events", Json::array({one})}}));
}

void Reports::Record(const ReportedEvent& event) {
    if (!send_ || !choices_.usage || !choices_.crashes) return;
    if (client_.empty()) client_ = AnyNumber();
    Post(client_, event, std::string(channel::kVersion));
}

void Reports::HostDied() {
    if (send_ && choices_.crashes == true) Post(AnyNumber(), {"app_problem", {{"kind", "host_exited_unexpectedly"}}}, std::string(channel::kVersion));
}

void Reports::Crashed(const std::string& code, const std::string& where, const std::string& release) {
    // Under a number of its own: which app it was that crashed is nobody's business.
    if (send_ && choices_.crashes == true) Post(AnyNumber(), {"app_crash", {{"code", code}, {"at", where}}}, release);
}

}
