#pragma once
#include <string>
#include <vector>

namespace agentterm {

/// `agenttermd-cli pairing-link`: asks the host that runs on this PC for a code, and prints the
/// link a device pairs with, for a PC that is reached without its window. Returns the status to
/// end with.
int PrintPairingLink(const std::vector<std::string>& words);

}
