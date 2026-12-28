#include <windows.h>

#include <exception>
#include <stdexcept>

#include "CrashNote.h"
#include "Test.h"

static int failures = 0;

std::vector<Test>& AllTests() {
    static std::vector<Test> tests;
    return tests;
}

void Fail(const char* file, int line, const std::string& what) {
    ++failures;
    std::cout << "  " << file << ":" << line << ": " << what << std::endl;
}

namespace {

// Something to find in the note: not made part of what calls it.
__declspec(noinline) void Crash(volatile int* nowhere) { *nowhere = 1; }

/// Crashes as asked, for the test of what is noted then, which starts this program again.
int CrashAs(const std::string& how, const char* note) {
    // Windows shows and sends nothing of it.
    SetErrorMode(SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX);
    agentterm::CrashNote::Install(note);
    if (how == "memory") Crash(nullptr);
    if (how == "terminate") std::terminate();
    if (how == "throw") throw std::runtime_error("nobody catches it");
    return 0;
}

}

int main(int count, char** arguments) {
    if (count == 4 && std::string(arguments[1]) == "--crash") return CrashAs(arguments[2], arguments[3]);
    SetConsoleOutputCP(CP_UTF8);
    int ran = 0, failed = 0;
    for (const Test& test : AllTests()) {
        if (count > 1 && test.name.find(arguments[1]) == std::string::npos) continue;
        const int before = failures;
        try {
            test.run();
        } catch (const std::exception& error) {
            Fail(test.name.c_str(), 0, std::string("threw ") + error.what());
        }
        ++ran;
        if (failures != before) {
            ++failed;
            std::cout << "FAILED " << test.name << std::endl;
        }
    }
    std::cout << ran << " tests, " << failed << " failed\n";
    return failed == 0 && ran > 0 ? 0 : 1;
}
