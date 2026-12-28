#pragma once
#include <filesystem>
#include <optional>
#include <string>

namespace agentterm {

/// Where the app crashed, noted in a file as it does and read when it is opened again. Only numbers:
/// the kind of crash, and the places in the program that led there, which its symbols name.
struct CrashNote {
    /// "c0000005".
    std::string code;
    /// "1a2b3c.4d5e6f": the innermost first, counted from where the program begins.
    std::string where;
    std::string release;

    /// From here on a crash of this program is noted there. Windows' own report of it still comes.
    static void Install(const std::filesystem::path& file);
    /// What the last run left, once.
    static std::optional<CrashNote> Take(const std::filesystem::path& file);
};

}
