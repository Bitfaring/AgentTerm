#include "CrashNote.h"

#include <windows.h>

#include <csignal>
#include <cstdlib>

#include "Channel.h"
#include "Files.h"
#include "Text.h"

namespace agentterm {

namespace {

constexpr int kMostPlaces = 10;

// Filled as it is installed: what crashed may not be able to find room for anything.
wchar_t file_[MAX_PATH * 2];
DWORD64 begins_ = 0, ends_ = 0;
LONG isNoted_ = 0;

struct Line {
    char text[256];
    DWORD length = 0;
    void Add(const char* words) {
        while (*words && length < sizeof text) text[length++] = *words++;
    }
    void AddHex(DWORD64 number, int digits) {
        char hex[16];
        int count = 0;
        do hex[count++] = "0123456789abcdef"[number & 15], number >>= 4;
        while (number || count < digits);
        while (count > 0 && length < sizeof text) text[length++] = hex[--count];
    }
};

/// The places in this program up the stack, each from where it is loaded.
struct Places {
    Line* line;
    int count = 0;
    void Add(DWORD64 address) {
        if (address < begins_ || address >= ends_ || count >= kMostPlaces) return;
        if (count++) line->Add(".");
        line->AddHex(address - begins_, 1);
    }
};

/// Follows the stack from where it crashed. False when that is not to be done: it crashed itself.
bool Follow(CONTEXT& context, Places& places) {
    __try {
        for (int depth = 0; depth < 64 && context.Rip && places.count < kMostPlaces; ++depth) {
            places.Add(context.Rip);
            DWORD64 image = 0, frame = 0;
            void* data = nullptr;
            if (const auto* entry = RtlLookupFunctionEntry(context.Rip, &image, nullptr)) {
                RtlVirtualUnwind(UNW_FLAG_NHANDLER, image, context.Rip, const_cast<PRUNTIME_FUNCTION>(entry), &context, &data, &frame, nullptr);
            } else {
                // A function that calls no other: what called it is on top of the stack.
                MEMORY_BASIC_INFORMATION stack{};
                if (!VirtualQuery(reinterpret_cast<void*>(context.Rsp), &stack, sizeof stack) || stack.State != MEM_COMMIT || (stack.Protect & (PAGE_NOACCESS | PAGE_GUARD))) break;
                context.Rip = *reinterpret_cast<DWORD64*>(context.Rsp);
                context.Rsp += 8;
            }
        }
        return true;
    } __except (EXCEPTION_EXECUTE_HANDLER) {
        return false;
    }
}

/// Follows the stack from here as Windows does, and adds what is above `crashed`. On Windows for ARM
/// its own libraries are not x64 code: what `Follow` reads of how to leave one, as the one every C++
/// exception is raised in, is not what is there (#379).
void FollowAsWindows(DWORD64 crashed, Places& places) {
    __try {
        void* stack[62];
        const int count = RtlCaptureStackBackTrace(0, ARRAYSIZE(stack), stack, nullptr);
        bool isAbove = false;
        for (int at = 0; at < count; ++at) {
            const auto address = reinterpret_cast<DWORD64>(stack[at]);
            if (address == crashed) isAbove = true;
            if (isAbove) places.Add(address);
        }
    } __except (EXCEPTION_EXECUTE_HANDLER) {
        // The note is written with what there is.
    }
}

void Note(DWORD code, CONTEXT context) {
    // One that crashes in here is not noted again.
    if (InterlockedExchange(&isNoted_, 1)) return;
    Line line{};
    line.AddHex(code, 8);
    line.Add(" ");
    Places places{&line};
    const DWORD64 crashed = context.Rip;
    if (!Follow(context, places) && !places.count) FollowAsWindows(crashed, places);
    if (!places.count) line.Add("0");
    line.Add(" ");
    line.Add(channel::kVersion.data());
    const HANDLE file = CreateFileW(file_, GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (file != INVALID_HANDLE_VALUE) {
        DWORD written = 0;
        WriteFile(file, line.text, line.length, &written, nullptr);
        CloseHandle(file);
    }
}

LONG WINAPI NoteException(EXCEPTION_POINTERS* about) {
    Note(about->ExceptionRecord->ExceptionCode, *about->ContextRecord);
    return EXCEPTION_CONTINUE_SEARCH;
}

/// The runtime ends the program by itself here, on any thread, and no filter sees it: an exception
/// that leaves what may throw none, a virtual function that is not there.
void NoteAbort(int) {
    CONTEXT context;
    RtlCaptureContext(&context);
    Note(DWORD(STATUS_FATAL_APP_EXIT), context);
}

}

void CrashNote::Install(const std::filesystem::path& file) {
    wcsncpy_s(file_, file.c_str(), _TRUNCATE);
    const auto* image = reinterpret_cast<const uint8_t*>(GetModuleHandleW(nullptr));
    begins_ = reinterpret_cast<DWORD64>(image);
    ends_ = begins_ + reinterpret_cast<const IMAGE_NT_HEADERS*>(image + reinterpret_cast<const IMAGE_DOS_HEADER*>(image)->e_lfanew)->OptionalHeader.SizeOfImage;
    // Room for this when it was the stack that ran out.
    ULONG room = 32 * 1024;
    SetThreadStackGuarantee(&room);
    SetUnhandledExceptionFilter(NoteException);
    std::signal(SIGABRT, NoteAbort);
    _set_invalid_parameter_handler([](const wchar_t*, const wchar_t*, const wchar_t*, unsigned, uintptr_t) { std::abort(); });
}

std::optional<CrashNote> CrashNote::Take(const std::filesystem::path& file) {
    const auto text = ReadText(file);
    if (!text) return std::nullopt;
    std::error_code ignored;
    std::filesystem::remove(file, ignored);
    const auto parts = Split(Trim(*text), ' ');
    if (parts.size() != 3 || parts[0].size() != 8) return std::nullopt;
    return CrashNote{parts[0], parts[1], parts[2]};
}

}
