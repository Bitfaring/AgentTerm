#include "Firewall.h"

#include <windows.h>

#include <netfw.h>
#include <shellapi.h>
#include <wrl/client.h>

#include "Channel.h"
#include "Files.h"
#include "Programs.h"
#include "Text.h"
#include "WebSocket.h"

namespace agentterm::firewall {

using Microsoft::WRL::ComPtr;

namespace {

/// COM for the time a function runs, on whatever thread it is.
struct Com {
    const HRESULT result = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    ~Com() {
        if (SUCCEEDED(result)) CoUninitialize();
    }
};

struct Text {
    BSTR text;
    explicit Text(const std::wstring& from) : text(SysAllocString(from.c_str())) {}
    ~Text() { SysFreeString(text); }
    Text(const Text&) = delete;
    Text& operator=(const Text&) = delete;
};

constexpr const char* kRefused = "It was not allowed.";

std::wstring RuleName() { return ToWide(std::string(channel::kAppName) + " host"); }

/// Tailscale gives its devices addresses in the second range.
constexpr const wchar_t* kFrom = L"LocalSubnet,100.64.0.0/255.192.0.0";

ComPtr<INetFwRules> Rules(HRESULT& result) {
    ComPtr<INetFwPolicy2> policy;
    ComPtr<INetFwRules> rules;
    result = CoCreateInstance(__uuidof(NetFwPolicy2), nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&policy));
    if (SUCCEEDED(result)) result = policy->get_Rules(&rules);
    return rules;
}

}

bool IsAllowed(const std::wstring& program) {
    const Com com;
    HRESULT result = S_OK;
    const auto rules = Rules(result);
    if (!rules) return false;
    const Text name(RuleName());
    ComPtr<INetFwRule> rule;
    if (FAILED(rules->Item(name.text, &rule)) || !rule) return false;
    VARIANT_BOOL isOn = VARIANT_FALSE;
    NET_FW_ACTION action = NET_FW_ACTION_BLOCK;
    BSTR path = nullptr;
    rule->get_Enabled(&isOn);
    rule->get_Action(&action);
    rule->get_ApplicationName(&path);
    // The app moved to another folder: the rule is for a program that is no longer this one.
    const bool isOurs = path && _wcsicmp(path, program.c_str()) == 0;
    SysFreeString(path);
    return isOurs && isOn == VARIANT_TRUE && action == NET_FW_ACTION_ALLOW;
}

std::string Allow(const std::wstring& program, uint16_t port) {
    const Com com;
    HRESULT result = S_OK;
    const auto rules = Rules(result);
    if (!rules) return ErrorWords(DWORD(result));
    const Text name(RuleName()), about(L"Lets the user's paired devices reach the terminals of this PC."), path(program), ports(std::to_wstring(port)), from(kFrom);
    // One of the same name, for another folder or port, would stay beside it.
    rules->Remove(name.text);
    ComPtr<INetFwRule> rule;
    result = CoCreateInstance(__uuidof(NetFwRule), nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&rule));
    if (FAILED(result)) return ErrorWords(DWORD(result));
    rule->put_Name(name.text);
    rule->put_Description(about.text);
    rule->put_ApplicationName(path.text);
    // Before the ports, which have no meaning without it.
    rule->put_Protocol(NET_FW_IP_PROTOCOL_TCP);
    rule->put_LocalPorts(ports.text);
    rule->put_RemoteAddresses(from.text);
    rule->put_Direction(NET_FW_RULE_DIR_IN);
    rule->put_Action(NET_FW_ACTION_ALLOW);
    rule->put_Profiles(NET_FW_PROFILE2_ALL);
    rule->put_Enabled(VARIANT_TRUE);
    result = rules->Add(rule.Get());
    return FAILED(result) ? ErrorWords(DWORD(result)) : std::string();
}

std::string Forget() {
    const Com com;
    HRESULT result = S_OK;
    const auto rules = Rules(result);
    if (rules) result = rules->Remove(Text(RuleName()).text);
    return FAILED(result) ? ErrorWords(DWORD(result)) : std::string();
}

namespace {

/// Runs the host's program as an administrator and waits for it. Empty when it did as asked.
std::string RunAsAdministrator(const std::wstring& program, const std::wstring& arguments) {
    SHELLEXECUTEINFOW ask{};
    ask.cbSize = sizeof ask;
    ask.fMask = SEE_MASK_NOCLOSEPROCESS | SEE_MASK_NOASYNC;
    ask.lpVerb = L"runas";
    ask.lpFile = program.c_str();
    ask.lpParameters = arguments.c_str();
    ask.nShow = SW_HIDE;
    if (!ShellExecuteExW(&ask)) return GetLastError() == ERROR_CANCELLED ? kRefused : ErrorWords(GetLastError());
    const OwnedHandle process(ask.hProcess);
    DWORD status = 1;
    if (WaitForSingleObject(process.Get(), 30'000) == WAIT_OBJECT_0) GetExitCodeProcess(process.Get(), &status);
    return status == 0 ? std::string() : "It ended with " + std::to_string(status) + ".";
}

}

bool AskToForget(const std::wstring& program) {
    return !IsAllowed(program) || RunAsAdministrator(program, L"--forget-devices").empty();
}

std::string AskToAllow(const std::wstring& program) {
    const std::string problem = RunAsAdministrator(program, L"--allow-devices " + std::to_wstring(LocalPort()));
    if (problem == kRefused) return problem;
    return problem.empty() && IsAllowed(program) ? std::string() : "Windows Firewall did not take the rule. An administrator may have to add it.";
}

}
