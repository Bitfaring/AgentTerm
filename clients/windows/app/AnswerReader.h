#pragma once
#include <windows.h>
#include <sapi.h>
#include <wrl/client.h>

#include <string>

namespace agentterm {

/// Reads an agent's answer aloud, with the voices Windows has and in the language it is written
/// in. Nothing of it is there while nothing is read.
class AnswerReader {
public:
    /// The window is sent `message` as it ends.
    AnswerReader(HWND window, UINT message) : window_(window), message_(message) {}
    ~AnswerReader() { Stop(); }

    /// Why it is not read, or nothing.
    std::string Read(const std::string& answer);
    void Stop();
    /// On `message`: whether that was all of it.
    void Told();
    bool IsReading() const { return bool(voice_); }

    static constexpr const char* kOnlyCode = "There is only code in this answer, which is not read aloud.";

private:
    HWND window_;
    UINT message_;
    Microsoft::WRL::ComPtr<ISpVoice> voice_;
};

}
