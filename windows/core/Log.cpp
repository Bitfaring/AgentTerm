#include "Log.h"

#include <windows.h>

#include <format>
#include <fstream>
#include <mutex>

#include "Files.h"

namespace agentterm {

namespace {
std::mutex mutex;
std::filesystem::path file;
constexpr uintmax_t kLargest = 1024 * 1024;
}

void StartLog(std::string_view name) {
    std::lock_guard lock(mutex);
    file = StateDirectory() / ToPath(std::string(name) + ".log");
    std::error_code ignored;
    std::filesystem::create_directories(file.parent_path(), ignored);
}

void Log(std::string_view line) {
    std::lock_guard lock(mutex);
    if (file.empty()) return;
    std::error_code error;
    const bool startsOver = std::filesystem::file_size(file, error) > kLargest && !error;
    SYSTEMTIME now;
    GetLocalTime(&now);
    std::ofstream(file, startsOver ? std::ios::trunc : std::ios::app)
        << std::format("{:04}-{:02}-{:02} {:02}:{:02}:{:02} [{}] {}\n", now.wYear, now.wMonth, now.wDay, now.wHour, now.wMinute, now.wSecond, GetCurrentProcessId(), line);
}

}
