#pragma once
#include <map>
#include <string>
#include <vector>

#include "Protocol.h"

namespace agentterm {

/// This PC's addresses by way, whether listened on or not.
using Addresses = std::map<RemoteWay, std::vector<std::string>>;

/// Of the interfaces that are up. On the local network only a private address, on Wi-Fi or a wire:
/// a PC given a public one is never opened to the internet. With AGENTTERM_LOCAL_ADDRESS and
/// AGENTTERM_TAILSCALE_ADDRESS a test gives its own, and with a state folder of its own and neither
/// there are none.
Addresses FindAddresses();
/// The addresses are a test's: nothing has to be let through a firewall for them.
bool AreAddressesGiven();

/// How Tailscale is doing, with its name for this PC when it is connected. Runs its command, which
/// takes a moment.
RemoteWayState AskTailscale(const Addresses& addresses);

/// "PC.local", by which the devices of the local network find this PC when its address changes.
std::string LocalName();

}
