#include "HostMarker.h"

#include "Files.h"
#include "Programs.h"

namespace agentterm {

namespace {
/// Between Windows' times, from 1601 in tenths of a microsecond, and seconds since 1970.
constexpr double kTicksPerSecond = 10'000'000, kUnixStart = 11'644'473'600;
}

std::filesystem::path HostMarker::File(uint16_t port) {
    return StateDirectory() / ("host-" + std::to_string(port) + ".json");
}

std::optional<std::pair<HostMarker, double>> HostMarker::Read(const std::filesystem::path& file) {
    const auto text = ReadText(file);
    const auto json = text ? ParseJson(*text) : std::nullopt;
    if (!json) return std::nullopt;
    try {
        HostMarker marker;
        json->at("pid").get_to(marker.pid);
        json->at("startedAt").get_to(marker.startedAt);
        json->at("sessions").get_to(marker.sessions);
        json->at("deaths").get_to(marker.deaths);
        marker.stopReason = Optional<std::string>(*json, "stopReason");
        double aliveAt = marker.startedAt;
        WIN32_FILE_ATTRIBUTE_DATA about;
        if (GetFileAttributesExW(file.c_str(), GetFileExInfoStandard, &about))
            aliveAt = double(uint64_t(about.ftLastWriteTime.dwHighDateTime) << 32 | about.ftLastWriteTime.dwLowDateTime) / kTicksPerSecond - kUnixStart;
        return std::pair(marker, aliveAt);
    } catch (const std::exception&) {
        return std::nullopt;
    }
}

void HostMarker::Write(const std::filesystem::path& file) const {
    Json json = {{"pid", pid}, {"startedAt", startedAt}, {"sessions", sessions}, {"deaths", deaths}};
    SetOptional(json, "stopReason", stopReason);
    WriteText(file, Dump(json));
}

void HostMarker::Touch(const std::filesystem::path& file) {
    std::error_code ignored;
    std::filesystem::last_write_time(file, std::filesystem::file_time_type::clock::now(), ignored);
}

bool HostMarker::IsRunning() const {
    if (pid == GetCurrentProcessId()) return false;
    const OwnedHandle process(OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid));
    if (!process) return false;
    DWORD status = 0;
    wchar_t path[1024];
    DWORD length = 1024;
    // The number may have been given to another program since.
    return GetExitCodeProcess(process.Get(), &status) && status == STILL_ACTIVE && QueryFullProcessImageNameW(process.Get(), 0, path, &length) &&
        _wcsicmp(std::filesystem::path(path).filename().c_str(), L"agenttermd.exe") == 0;
}

namespace failure_log {

static std::filesystem::path File() { return StateDirectory() / "failures.json"; }

std::vector<PartFailure> Read() {
    const auto text = ReadText(File());
    const auto json = text ? ParseJson(*text) : std::nullopt;
    if (!json) return {};
    try {
        return json->get<std::vector<PartFailure>>();
    } catch (const std::exception&) {
        return {};
    }
}

void Write(const std::vector<PartFailure>& failures) {
    if (failures.empty()) {
        std::error_code ignored;
        std::filesystem::remove(File(), ignored);
        return;
    }
    WriteText(File(), Dump(Json(failures)));
}

}

}
