#pragma once
#include <string_view>

namespace agentterm {

/// Writes a line in `name`.log in the state folder, started over once it is large. Until
/// `StartLog` was called nothing is written. No secret goes in here.
void StartLog(std::string_view name);
void Log(std::string_view line);

}
