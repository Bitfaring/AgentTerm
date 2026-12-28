#include "StartAtLogin.h"

#include <windows.h>

#include "Channel.h"
#include "Files.h"
#include "Programs.h"
#include "Text.h"

namespace agentterm {

namespace {
constexpr const wchar_t* kRun = L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";
constexpr const wchar_t* kApproved = L"Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\StartupApproved\\Run";

std::wstring ValueName() { return ToWide(channel::kAppName); }
std::wstring Command() { return Quoted((ProgramDirectory() / "agenttermd.exe").wstring()); }
}

std::optional<StartAtLogin> StartAtLogin::OfThisBuild() {
    if (Variable("AGENTTERM_STATE_DIR")) return std::nullopt;
    return StartAtLogin();
}

bool StartAtLogin::IsOn() const {
    wchar_t command[1024];
    DWORD size = sizeof command;
    if (RegGetValueW(HKEY_CURRENT_USER, kRun, ValueName().c_str(), RRF_RT_REG_SZ, nullptr, command, &size) != ERROR_SUCCESS || Command() != command) return false;
    // Windows keeps the user's switch there: an odd first byte is off.
    BYTE approved[12] = {};
    size = sizeof approved;
    return RegGetValueW(HKEY_CURRENT_USER, kApproved, ValueName().c_str(), RRF_RT_REG_BINARY, nullptr, approved, &size) != ERROR_SUCCESS || (approved[0] & 1) == 0;
}

void StartAtLogin::Refresh() const {
    wchar_t command[1024];
    DWORD size = sizeof command;
    const std::wstring name = ValueName(), own = Command();
    if (RegGetValueW(HKEY_CURRENT_USER, kRun, name.c_str(), RRF_RT_REG_SZ, nullptr, command, &size) != ERROR_SUCCESS || own == command) return;
    // The user's switch in Windows' own list stays as it is.
    RegSetKeyValueW(HKEY_CURRENT_USER, kRun, name.c_str(), REG_SZ, own.c_str(), DWORD((own.size() + 1) * sizeof(wchar_t)));
}

unsigned long StartAtLogin::Set(bool isOn) const {
    const std::wstring name = ValueName();
    if (!isOn) {
        const LSTATUS result = RegDeleteKeyValueW(HKEY_CURRENT_USER, kRun, name.c_str());
        return result == ERROR_FILE_NOT_FOUND ? ERROR_SUCCESS : result;
    }
    RegDeleteKeyValueW(HKEY_CURRENT_USER, kApproved, name.c_str());
    const std::wstring command = Command();
    return RegSetKeyValueW(HKEY_CURRENT_USER, kRun, name.c_str(), REG_SZ, command.c_str(), DWORD((command.size() + 1) * sizeof(wchar_t)));
}

}
