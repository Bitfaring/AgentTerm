#include "Addresses.h"

#include <winsock2.h>
#include <ws2tcpip.h>

#include <iphlpapi.h>
#include <netioapi.h>

#include "Files.h"
#include "Json.h"
#include "Programs.h"
#include "Text.h"
#include "UserPrograms.h"

namespace agentterm {

namespace {

bool IsPrivate(uint32_t address) {
    return (address & 0xFF000000) == 0x0A000000 || (address & 0xFFF00000) == 0xAC100000 || (address & 0xFFFF0000) == 0xC0A80000;
}

bool IsTailscales(uint32_t address) { return (address & 0xFFC00000) == 0x64400000; }

std::string AddressText(uint32_t address) {
    return std::to_string(address >> 24) + "." + std::to_string((address >> 16) & 0xFF) + "." + std::to_string((address >> 8) & 0xFF) + "." + std::to_string(address & 0xFF);
}

/// A card, not one a program made up: the network of a virtual machine has private addresses too,
/// which no other device reaches.
bool IsHardware(const IP_ADAPTER_ADDRESSES& adapter) {
    MIB_IF_ROW2 row{};
    row.InterfaceLuid = adapter.Luid;
    return GetIfEntry2(&row) == NO_ERROR && row.InterfaceAndOperStatusFlags.HardwareInterface;
}

std::optional<std::wstring> TailscaleCommand() {
    wchar_t folder[MAX_PATH];
    if (GetEnvironmentVariableW(L"ProgramFiles", folder, MAX_PATH)) {
        const std::wstring usual = std::wstring(folder) + L"\\Tailscale\\tailscale.exe";
        if (GetFileAttributesW(usual.c_str()) != INVALID_FILE_ATTRIBUTES) return usual;
    }
    return FindProgram(L"tailscale.exe", UserEnvironment());
}

}

bool AreAddressesGiven() {
    return Variable("AGENTTERM_STATE_DIR") || Variable("AGENTTERM_LOCAL_ADDRESS") || Variable("AGENTTERM_TAILSCALE_ADDRESS");
}

Addresses FindAddresses() {
    Addresses found{{RemoteWay::Local, {}}, {RemoteWay::Tailscale, {}}};
    if (AreAddressesGiven()) {
        if (const auto given = Variable("AGENTTERM_LOCAL_ADDRESS")) found[RemoteWay::Local].push_back(*given);
        if (const auto given = Variable("AGENTTERM_TAILSCALE_ADDRESS")) found[RemoteWay::Tailscale].push_back(*given);
        return found;
    }
    ULONG size = 32 * 1024;
    std::vector<uint8_t> storage;
    ULONG result = ERROR_BUFFER_OVERFLOW;
    for (int attempt = 0; attempt < 4 && result == ERROR_BUFFER_OVERFLOW; ++attempt) {
        storage.resize(size);
        result = GetAdaptersAddresses(AF_INET, GAA_FLAG_SKIP_ANYCAST | GAA_FLAG_SKIP_MULTICAST | GAA_FLAG_SKIP_DNS_SERVER | GAA_FLAG_INCLUDE_GATEWAYS, nullptr, reinterpret_cast<IP_ADAPTER_ADDRESSES*>(storage.data()), &size);
    }
    if (result != NO_ERROR) return found;
    for (const auto* adapter = reinterpret_cast<const IP_ADAPTER_ADDRESSES*>(storage.data()); adapter; adapter = adapter->Next) {
        if (adapter->OperStatus != IfOperStatusUp) continue;
        const bool isTailscale = std::wstring_view(adapter->Description).find(L"Tailscale") != std::wstring_view::npos;
        // With a way out: a card shared with virtual machines has its address on a made up one.
        const bool isLocal = !isTailscale && (adapter->IfType == IF_TYPE_ETHERNET_CSMACD || adapter->IfType == IF_TYPE_IEEE80211) && (adapter->FirstGatewayAddress || IsHardware(*adapter));
        for (const auto* one = adapter->FirstUnicastAddress; one; one = one->Next) {
            const uint32_t address = ntohl(reinterpret_cast<const sockaddr_in*>(one->Address.lpSockaddr)->sin_addr.s_addr);
            if (isTailscale && IsTailscales(address)) found[RemoteWay::Tailscale].push_back(AddressText(address));
            if (isLocal && IsPrivate(address)) {
                // The one with a way out first: it is the network the devices are on.
                auto& local = found[RemoteWay::Local];
                local.insert(adapter->FirstGatewayAddress ? local.begin() : local.end(), AddressText(address));
            }
        }
    }
    return found;
}

RemoteWayState AskTailscale(const Addresses& addresses) {
    RemoteWayState state;
    state.way = RemoteWay::Tailscale;
    const auto& own = addresses.at(RemoteWay::Tailscale);
    if (AreAddressesGiven()) {
        state.readiness = own.empty() ? "notInstalled" : "ready";
        if (!own.empty()) state.host = own.front();
        return state;
    }
    const auto command = TailscaleCommand();
    if (!command) {
        state.readiness = "notInstalled";
        return state;
    }
    std::string backend, name;
    if (const auto said = Run(*command, {L"status", L"--json"}, std::chrono::seconds(4))) {
        if (const auto json = ParseJson(said->output); json && json->is_object()) {
            if (json->contains("BackendState") && (*json)["BackendState"].is_string()) backend = (*json)["BackendState"];
            if (json->contains("Self") && (*json)["Self"].is_object()) name = (*json)["Self"].value("DNSName", "");
        }
    }
    // An address on its own card is proof enough, even when its command cannot be asked.
    if (!own.empty() && (backend.empty() || backend == "Running")) {
        if (name.ends_with('.')) name.pop_back();
        state.readiness = "ready";
        state.host = name.empty() ? own.front() : name;
    } else {
        state.readiness = backend == "NeedsLogin" ? "needsLogin" : "notConnected";
    }
    return state;
}

std::string LocalName() { return ComputerName() + ".local"; }

}
