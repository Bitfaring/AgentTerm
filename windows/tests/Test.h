#pragma once
#include <functional>
#include <iostream>
#include <sstream>
#include <string>
#include <vector>

// A test registers itself; `agentterm-tests <part of a name>` runs only those.

struct Test {
    std::string name;
    std::function<void()> run;
};
std::vector<Test>& AllTests();
void Fail(const char* file, int line, const std::string& what);

struct Registered {
    Registered(const char* name, std::function<void()> run) { AllTests().push_back({name, std::move(run)}); }
};

#define TEST(name)                                       \
    static void name();                                  \
    static const Registered registered_##name(#name, name); \
    static void name()

#define CHECK(condition) \
    do {                 \
        if (!(condition)) Fail(__FILE__, __LINE__, #condition); \
    } while (false)

template <typename A, typename B>
void CheckEqual(const char* file, int line, const char* what, const A& a, const B& b) {
    if (a == b) return;
    if constexpr (requires { std::cout << a << b; }) {
        std::ostringstream text;
        text << what << ": " << a << " is not " << b;
        Fail(file, line, text.str());
    } else {
        Fail(file, line, what);
    }
}
#define CHECK_EQUAL(a, b) CheckEqual(__FILE__, __LINE__, #a " == " #b, a, b)
