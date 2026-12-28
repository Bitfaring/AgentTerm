#pragma once
#include <filesystem>
#include <optional>
#include <string>
#include <string_view>

#include "Json.h"

namespace agentterm {

/// A variable of the environment, or nothing when it is not set or empty.
std::optional<std::string> Variable(const char* name);

/// Where this build keeps what it keeps. A test has its own, by AGENTTERM_STATE_DIR.
std::filesystem::path StateDirectory();
/// The user's folder, or a test's, by AGENTTERM_HOME.
std::string HomeDirectory();
/// The port of this build's host on this computer, or a test's, by AGENTTERM_PORT.
uint16_t LocalPort();
/// The folder of the program that runs.
std::filesystem::path ProgramDirectory();
/// What this computer is called.
std::string ComputerName();

std::optional<std::string> ReadText(const std::filesystem::path& file);
/// All of it or nothing: another program never reads half.
bool WriteText(const std::filesystem::path& file, std::string_view text);
/// The same for a file of another program's, which may be a link: what it links to is written.
bool WriteThroughLinks(const std::filesystem::path& file, std::string_view text);
/// Puts a file that cannot be read beside, so that it is not written over: where it went.
std::optional<std::filesystem::path> SetAside(const std::filesystem::path& file);

/// The secret the window signs in to the host with, made the first time it is asked for. Only what
/// runs as the user can read it.
std::string LocalToken();

// Paths go between the devices with slashes, as the iPhone and the Mac take them apart:
// "C:/Users/me/code".

std::filesystem::path ToPath(std::string_view text);
std::string FromPath(const std::filesystem::path& path);
/// Full, with slashes, a capital for its drive, and none at the end but a drive's own.
std::string NormalizedPath(std::string_view text);
/// The last part of a path, or the drive.
std::string LastPart(std::string_view path);
/// With the home folder as "~".
std::string ShortPath(std::string_view path, std::string_view home);
bool IsFolder(std::string_view path);
/// A path as an argument, for PowerShell, cmd and the agents: quoted when it has to be. PowerShell
/// reads more in double quotes than cmd does, so what it would read goes in single ones.
std::string QuotedPath(const std::string& path);

}
