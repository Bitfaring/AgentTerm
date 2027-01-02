#pragma once
#include <string>
#include <vector>

#include "ComputerFiles.h"

namespace agentterm {

/// A file a device asked for by the path that stands in a terminal: the first there is, looked for in
/// each folder. What is read is what the user of this PC could read, as all a device does is theirs.
/// Nothing of another computer: to open a path there signs in to it, and any program could have
/// written one in the terminal. The folders themselves may be on one.
FileRead ReadComputerFile(const std::string& written, const std::vector<std::string>& folders, const std::string& home);

}
