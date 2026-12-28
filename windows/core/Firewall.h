#pragma once
#include <string>

namespace agentterm::firewall {

/// Whether Windows lets other devices reach this host: an inbound rule of ours for `program`
/// (agenttermd.exe) is there and on. Without one Windows would ask in a window of its own the first
/// time the host listens, so the host does not until then.
bool IsAllowed(const std::wstring& program);

/// Adds the rule: TCP on the host's port, from the local network and from Tailscale's addresses
/// only. Needs an administrator, so it runs in a process of its own (`agenttermd --allow-devices`).
/// Empty when it worked, or why not.
std::string Allow(const std::wstring& program, uint16_t port);

/// Asks the user for an administrator's consent and adds the rule. Waits until it is done.
std::string AskToAllow(const std::wstring& program);

}
