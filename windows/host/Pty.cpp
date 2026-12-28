#include "Pty.h"

#include <algorithm>
#include <chrono>
#include <vector>

#include "Files.h"
#include "Log.h"
#include "Text.h"
#include "WebSocket.h"

namespace agentterm {

namespace {

struct ConPty {
    decltype(&CreatePseudoConsole) create = CreatePseudoConsole;
    decltype(&ResizePseudoConsole) resize = ResizePseudoConsole;
    decltype(&ClosePseudoConsole) close = ClosePseudoConsole;
    DWORD flags = 0;
};

template <typename Function>
bool Load(HMODULE module, const char* name, Function& function) {
    const FARPROC found = GetProcAddress(module, name);
    if (found) function = reinterpret_cast<Function>(reinterpret_cast<void*>(found));
    return found != nullptr;
}

const ConPty& Console() {
    static const ConPty kLoaded = [] {
        ConPty bundled;
        const auto library = ProgramDirectory() / "conpty.dll";
        std::error_code ignored;
        if (!std::filesystem::exists(library, ignored) || !std::filesystem::exists(ProgramDirectory() / "OpenConsole.exe", ignored)) return ConPty{};
        const HMODULE module = LoadLibraryExW(library.c_str(), nullptr, LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32);
        if (!module || !Load(module, "ConptyCreatePseudoConsole", bundled.create) || !Load(module, "ConptyResizePseudoConsole", bundled.resize) ||
            !Load(module, "ConptyClosePseudoConsole", bundled.close)) {
            Log("the ConPTY beside the host cannot be used: Windows' own is");
            return ConPty{};
        }
        // PSEUDOCONSOLE_GLYPH_WIDTH_GRAPHEMES: an emoji of several characters takes the columns of
        // one, as in the emulators that show it.
        bundled.flags = 0x08;
        return bundled;
    }();
    return kLoaded;
}

COORD ToCoord(TermSize size) {
    size = size.Clamped();
    return {SHORT(size.cols), SHORT(size.rows)};
}

}

std::unique_ptr<Pty> Pty::Start(const Launch& launch, std::string& problem) {
    std::unique_ptr<Pty> pty(new Pty);
    HANDLE inputRead = nullptr, inputWrite = nullptr, outputRead = nullptr, outputWrite = nullptr;
    const bool hasPipes = CreatePipe(&inputRead, &inputWrite, nullptr, 0) && CreatePipe(&outputRead, &outputWrite, nullptr, 256 * 1024);
    OwnedHandle theirInput(inputRead), theirOutput(outputWrite);
    pty->input_ = OwnedHandle(inputWrite);
    pty->output_ = OwnedHandle(outputRead);
    if (!hasPipes) {
        problem = "No terminal could be made: " + ErrorWords(GetLastError());
        return nullptr;
    }
    const HRESULT made = Console().create(ToCoord(launch.size), inputRead, outputWrite, Console().flags, &pty->console_);
    theirInput.Close();
    theirOutput.Close();
    if (FAILED(made)) {
        pty->console_ = nullptr;
        problem = "No terminal could be made: " + ErrorWords(DWORD(made));
        return nullptr;
    }

    SIZE_T size = 0;
    InitializeProcThreadAttributeList(nullptr, 1, 0, &size);
    std::vector<uint8_t> storage(size);
    STARTUPINFOEXW startup{};
    startup.StartupInfo.cb = sizeof startup;
    // With none given: this process's own, when it has any, would be used in the terminal's place.
    startup.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
    startup.lpAttributeList = reinterpret_cast<LPPROC_THREAD_ATTRIBUTE_LIST>(storage.data());
    std::wstring line = launch.commandLine;
    PROCESS_INFORMATION started{};
    BOOL isStarted = InitializeProcThreadAttributeList(startup.lpAttributeList, 1, 0, &size);
    if (isStarted) {
        isStarted = UpdateProcThreadAttribute(startup.lpAttributeList, 0, PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE, pty->console_, sizeof pty->console_, nullptr, nullptr) &&
            CreateProcessW(nullptr, line.data(), nullptr, nullptr, FALSE, EXTENDED_STARTUPINFO_PRESENT | CREATE_UNICODE_ENVIRONMENT,
                launch.environment.empty() ? nullptr : const_cast<wchar_t*>(launch.environment.data()), launch.cwd.empty() ? nullptr : launch.cwd.c_str(), &startup.StartupInfo, &started);
        const DWORD error = GetLastError();
        DeleteProcThreadAttributeList(startup.lpAttributeList);
        SetLastError(error);
    }
    if (!isStarted) {
        problem = ToUtf8(launch.commandLine) + " could not be started: " + ErrorWords(GetLastError());
        pty->output_.Close();
        pty->CloseConsole();
        return nullptr;
    }
    CloseHandle(started.hThread);
    pty->process_ = OwnedHandle(started.hProcess);
    pty->processId_ = started.dwProcessId;
    return pty;
}

void Pty::Listen(Events events) {
    events_ = std::move(events);
    reader_ = std::thread([this] { Read(); });
    writer_ = std::thread([this] { Feed(); });
    waiter_ = std::thread([this] {
        WaitForSingleObject(process_.Get(), INFINITE);
        // Only once the terminal is gone does its output end; what was written last still comes.
        CloseConsole();
    });
}

Pty::~Pty() {
    if (!reader_.joinable()) {
        CloseConsole();
        return;
    }
    isSilent_ = true;
    HangUp();
    if (WaitForSingleObject(process_.Get(), 3000) != WAIT_OBJECT_0) Kill();
    closer_.join();
    waiter_.join();
    reader_.join();
    {
        std::lock_guard lock(mutex_);
        isOver_ = true;
    }
    wake_.notify_all();
    CancelSynchronousIo(writer_.native_handle());
    writer_.join();
}

void Pty::CloseConsole() {
    HPCON console = nullptr;
    {
        std::lock_guard lock(consoleMutex_);
        std::swap(console, console_);
    }
    // Its output has to be read until it is closed.
    PauseReading(false);
    if (console) Console().close(console);
}

void Pty::AnswerFirstQuestion(Bytes& output) {
    // ConPTY asks what kind of terminal it is on, and lets the program begin once it knows, or
    // after three seconds. A phone's answer would take a while: the host gives it.
    constexpr std::string_view kQuestion = "\x1b[c";
    const size_t at = AsText(output).find(kQuestion);
    seen_ += output.size();
    if (at == std::string_view::npos) {
        hasAsked_ = seen_ > 4096;
        return;
    }
    hasAsked_ = true;
    output.erase(output.begin() + ptrdiff_t(at), output.begin() + ptrdiff_t(at + kQuestion.size()));
    Write(AsBytes("\x1b[?61;6;7;21;22;23;24;28;32;42c"));
}

void Pty::Read() {
    // ConPTY writes a line at a time, and each piece is told to every device by itself. Pieces that
    // come right after one another are gathered for a moment; one that comes alone, as the echo of
    // a key does, goes on at once.
    constexpr auto kTogether = std::chrono::milliseconds(2);
    constexpr LONGLONG kGather = -20'000;
    const OwnedHandle timer(CreateWaitableTimerExW(nullptr, nullptr, CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, TIMER_ALL_ACCESS));
    std::chrono::steady_clock::time_point last;
    Bytes buffer(64 * 1024);
    while (true) {
        {
            std::unique_lock lock(mutex_);
            wake_.wait(lock, [&] { return !isPaused_ || isSilent_; });
        }
        DWORD count = 0;
        if (!ReadFile(output_.Get(), buffer.data(), DWORD(buffer.size()), &count, nullptr) || count == 0) break;
        if (timer && std::chrono::steady_clock::now() - last < kTogether) {
            const LARGE_INTEGER moment{.QuadPart = kGather};
            if (SetWaitableTimer(timer.Get(), &moment, 0, nullptr, nullptr, FALSE)) WaitForSingleObject(timer.Get(), 100);
            DWORD more = 0, read = 0;
            while (count < buffer.size() && PeekNamedPipe(output_.Get(), nullptr, 0, nullptr, &more, nullptr) && more > 0 &&
                ReadFile(output_.Get(), buffer.data() + count, DWORD(std::min<size_t>(more, buffer.size() - count)), &read, nullptr) && read > 0)
                count += read;
        }
        last = std::chrono::steady_clock::now();
        Bytes piece(buffer.begin(), buffer.begin() + ptrdiff_t(count));
        if (!hasAsked_) AnswerFirstQuestion(piece);
        if (!piece.empty() && !isSilent_) events_.output(std::move(piece));
    }
    WaitForSingleObject(process_.Get(), INFINITE);
    DWORD code = 0;
    GetExitCodeProcess(process_.Get(), &code);
    if (!isSilent_) events_.exited(int32_t(code));
}

void Pty::Feed() {
    std::unique_lock lock(mutex_);
    while (true) {
        wake_.wait(lock, [&] { return isOver_ || !typed_.empty(); });
        if (isOver_) return;
        const Bytes next = std::move(typed_.front());
        typed_.pop_front();
        lock.unlock();
        DWORD written = 0;
        for (size_t at = 0; at < next.size(); at += written)
            if (!WriteFile(input_.Get(), next.data() + at, DWORD(next.size() - at), &written, nullptr)) break;
        lock.lock();
    }
}

void Pty::Write(ByteView bytes) {
    if (bytes.empty()) return;
    {
        std::lock_guard lock(mutex_);
        typed_.emplace_back(bytes.begin(), bytes.end());
    }
    wake_.notify_all();
}

void Pty::Resize(TermSize size) {
    std::lock_guard lock(consoleMutex_);
    if (console_) Console().resize(console_, ToCoord(size));
}

void Pty::PauseReading(bool isPaused) {
    {
        std::lock_guard lock(mutex_);
        isPaused_ = isPaused;
    }
    wake_.notify_all();
}

void Pty::HangUp() {
    // Older ConPTYs wait in the call until every program is gone.
    if (!closer_.joinable()) closer_ = std::thread([this] { CloseConsole(); });
}

void Pty::Kill() {
    TerminateProcess(process_.Get(), 1);
}

}
