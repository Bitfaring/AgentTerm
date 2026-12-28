#include <windows.h>

#include <exception>

#include "Test.h"

static int failures = 0;

std::vector<Test>& AllTests() {
    static std::vector<Test> tests;
    return tests;
}

void Fail(const char* file, int line, const std::string& what) {
    ++failures;
    std::cout << "  " << file << ":" << line << ": " << what << "\n";
}

int main(int count, char** arguments) {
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
