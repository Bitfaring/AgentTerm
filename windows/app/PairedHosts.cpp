#include "PairedHosts.h"

#include <windows.h>
#include <dpapi.h>

#include <algorithm>

#include "Files.h"
#include "Log.h"
#include "Text.h"

namespace agentterm {

namespace {

std::filesystem::path File() { return StateDirectory() / "computers.dat"; }

std::optional<std::string> Protected(std::string_view text, bool isSealing) {
    DATA_BLOB in{DWORD(text.size()), reinterpret_cast<BYTE*>(const_cast<char*>(text.data()))}, out{};
    const BOOL worked = isSealing ? CryptProtectData(&in, L"AgentTerm", nullptr, nullptr, nullptr, CRYPTPROTECT_UI_FORBIDDEN, &out)
                                  : CryptUnprotectData(&in, nullptr, nullptr, nullptr, nullptr, CRYPTPROTECT_UI_FORBIDDEN, &out);
    if (!worked) return std::nullopt;
    std::string result(reinterpret_cast<const char*>(out.pbData), out.cbData);
    SecureZeroMemory(out.pbData, out.cbData);
    LocalFree(out.pbData);
    return result;
}

}

PairedHosts::PairedHosts() {
    const auto kept = ReadText(File());
    if (!kept) return;
    const auto text = Protected(*kept, false);
    const auto json = text ? ParseJson(*text) : std::nullopt;
    try {
        for (const Json& one : json.value()) hosts_.push_back({one.at("id"), one.at("name"), one.at("port"), one.at("token"), one.at("routes")});
    } catch (const std::exception&) {
        hosts_.clear();
        SetAside(File());
        problem_ = "The computers this PC was paired with could not be read. Pair with them again.";
        Log("the paired computers could not be read");
    }
}

const PairedHost* PairedHosts::Find(const std::string& id) const {
    const auto found = std::find_if(hosts_.begin(), hosts_.end(), [&](const PairedHost& host) { return host.id == id; });
    return found == hosts_.end() ? nullptr : &*found;
}

std::string PairedHosts::Put(PairedHost host) {
    const auto found = std::find_if(hosts_.begin(), hosts_.end(), [&](const PairedHost& known) { return known.id == host.id; });
    if (found == hosts_.end())
        hosts_.push_back(std::move(host));
    else
        *found = std::move(host);
    return Save();
}

std::string PairedHosts::Remove(const std::string& id) {
    std::erase_if(hosts_, [&](const PairedHost& host) { return host.id == id; });
    return Save();
}

std::string PairedHosts::Save() const {
    Json json = Json::array();
    for (const PairedHost& host : hosts_) json.push_back({{"id", host.id}, {"name", host.name}, {"port", host.port}, {"token", host.token}, {"routes", host.routes}});
    const auto kept = Protected(Dump(json), true);
    if (kept && WriteText(File(), *kept)) return {};
    return "What this PC is paired with could not be kept in " + FromPath(StateDirectory()) + ".";
}

}
