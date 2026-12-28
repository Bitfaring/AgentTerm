#pragma once
#include <optional>
#include <string>
#include <vector>

#include "Protocol.h"

namespace agentterm {

/// Another computer whose sessions this PC may use, as it was paired by a link of it.
struct PairedHost {
    /// This device's number at that host.
    std::string id;
    std::string name;
    uint16_t port = 0;
    std::string token;
    std::vector<Route> routes;

    /// Whether the two are one computer, paired with once more: no way tells them apart, and one of
    /// their names is the same. Two Macs on two networks can both be `mac.local`.
    bool IsSame(const PairedHost& other) const;
};

/// The computers this PC is paired with, in a file only this user of Windows can read: it is
/// encrypted with their key (DPAPI), as the Mac keeps its own in the keychain.
class PairedHosts {
public:
    PairedHosts();
    const std::vector<PairedHost>& All() const { return hosts_; }
    const PairedHost* Find(const std::string& id) const;
    /// Added, or in place of the one with its number or of the same computer. Empty, or why it was not kept.
    std::string Put(PairedHost host);
    std::string Remove(const std::string& id);
    /// What was found wrong when they were read.
    const std::string& Problem() const { return problem_; }

private:
    std::string Save() const;
    std::vector<PairedHost> hosts_;
    std::string problem_;
};

}
