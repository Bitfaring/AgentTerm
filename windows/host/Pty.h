#pragma once
#include <windows.h>

#include <atomic>
#include <condition_variable>
#include <deque>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <thread>

#include "Bytes.h"
#include "Programs.h"
#include "Protocol.h"

namespace agentterm {

/// A program on a terminal of its own (ConPTY). The one beside this program is used, Windows
/// Terminal's own, which is newer and the same on every Windows; or Windows' where it is missing.
class Pty {
public:
    struct Launch {
        std::wstring commandLine;
        std::wstring cwd;
        /// As CreateProcess takes it: "NAME=value\0…\0\0".
        std::wstring environment;
        TermSize size;
    };
    /// Both come from threads of the terminal's own; `exited` last, once.
    struct Events {
        std::function<void(Bytes)> output;
        std::function<void(int32_t)> exited;
    };

    /// Null with `problem` filled when it does not start.
    static std::unique_ptr<Pty> Start(const Launch& launch, std::string& problem);
    /// Its output is read, and what is typed is written, from now on.
    void Listen(Events events);
    /// Ends what still runs, and waits for the threads.
    ~Pty();

    void Write(ByteView bytes);
    void Resize(TermSize size);
    /// Past what a client's screen can take, the program waits instead of the host keeping it all.
    void PauseReading(bool isPaused);
    /// Takes the terminal away, which tells every program on it to end, as closing a window does.
    void HangUp();
    void Kill();
    DWORD ProcessId() const { return processId_; }

private:
    Pty() = default;
    void Read();
    void Feed();
    void CloseConsole();
    /// Answers the question ConPTY begins with, and takes it out of the output.
    void AnswerFirstQuestion(Bytes& output);

    Events events_;
    OwnedHandle input_, output_, process_;
    DWORD processId_ = 0;
    std::mutex consoleMutex_;
    HPCON console_ = nullptr;

    std::mutex mutex_;
    std::condition_variable wake_;
    std::deque<Bytes> typed_;
    bool isPaused_ = false;
    bool isOver_ = false;
    bool hasAsked_ = false;
    size_t seen_ = 0;

    /// Set once nobody is to hear of it any more.
    std::atomic<bool> isSilent_ = false;
    std::thread reader_, writer_, waiter_, closer_;
};

}
