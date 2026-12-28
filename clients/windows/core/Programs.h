#pragma once
#include <windows.h>

#include <chrono>
#include <optional>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

namespace agentterm {

/// A handle closed when it goes.
class OwnedHandle {
public:
    OwnedHandle() = default;
    explicit OwnedHandle(HANDLE handle) : handle_(handle == INVALID_HANDLE_VALUE ? nullptr : handle) {}
    OwnedHandle(OwnedHandle&& other) noexcept : handle_(std::exchange(other.handle_, nullptr)) {}
    OwnedHandle& operator=(OwnedHandle&& other) noexcept {
        std::swap(handle_, other.handle_);
        return *this;
    }
    ~OwnedHandle() { Close(); }
    void Close() {
        if (handle_) CloseHandle(handle_);
        handle_ = nullptr;
    }
    HANDLE Get() const { return handle_; }
    explicit operator bool() const { return handle_ != nullptr; }

private:
    HANDLE handle_ = nullptr;
};

/// An argument as `CommandLineToArgvW` and the C runtime take a command line apart.
std::wstring Quoted(std::wstring_view argument);
std::wstring CommandLine(const std::wstring& program, const std::vector<std::wstring>& arguments);

/// Whether Windows lets a process through no junction an administrator did not make (its
/// RedirectionGuard). Installers turn it on for themselves, and all they start inherits it.
bool IsGuarded(HANDLE process);
/// Starts a program that stays when this one goes, with no window and in no job of this one's. It is
/// not guarded when this one is: Codex, for one, is installed behind a junction. Nothing when it
/// does not start, and `GetLastError` says why.
OwnedHandle StartToStay(const std::wstring& program, const std::vector<std::wstring>& arguments, const std::wstring& folder);

struct Ran {
    DWORD status = 0;
    std::string output;
};

/// Runs a program without a window and reads what it says. Nothing when it does not start or takes
/// longer than `patience`: it is then ended.
std::optional<Ran> Run(const std::wstring& program, const std::vector<std::wstring>& arguments, std::chrono::milliseconds patience);
/// The same for a command line that is written already. With `input` given to it, and all it started
/// ended with it. `stopping`, once set, ends it as too long a time does.
std::optional<Ran> RunLine(const std::wstring& program, std::wstring line, std::chrono::milliseconds patience, std::optional<std::string_view> input = std::nullopt, HANDLE stopping = nullptr);

}
