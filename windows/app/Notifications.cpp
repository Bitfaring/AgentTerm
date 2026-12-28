#include "Notifications.h"

#include <windows.h>

#include <algorithm>

// Windows' own headers do not stand this program's warnings.
#pragma warning(push, 0)
#include <winrt/Windows.Data.Xml.Dom.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.UI.Notifications.h>
#pragma warning(pop)

#include "Channel.h"
#include "Files.h"
#include "Log.h"
#include "Programs.h"
#include "Text.h"

namespace agentterm {

namespace {

namespace toasts = winrt::Windows::UI::Notifications;
using winrt::Windows::Data::Xml::Dom::XmlDocument;
using winrt::Windows::Data::Xml::Dom::XmlElement;

/// What a toast can hold.
constexpr size_t kMostActions = 5;
constexpr const wchar_t* kReply = L"reply";
constexpr const wchar_t* kChoice = L"choice-";

bool IsTrial() { return Variable("AGENTTERM_STATE_DIR").has_value(); }

/// What the app is to Windows' notifications: each build its own.
std::wstring AppId() {
    // An app of a trial, which has a state folder of its own, shares none with the user's.
    return IsTrial() ? L"Bitfaring.AgentTermTrial" : channel::kIsRelease ? L"Bitfaring.AgentTerm" : L"Bitfaring.AgentTermDev";
}

/// The picture beside a notification: a file is asked for, not a resource.
std::wstring Picture() {
    const auto file = StateDirectory() / "notification.png";
    const HMODULE own = GetModuleHandleW(nullptr);
    const HRSRC group = FindResourceW(own, MAKEINTRESOURCEW(1), RT_GROUP_ICON);
    const HGLOBAL loaded = group ? LoadResource(own, group) : nullptr;
    const auto* directory = loaded ? static_cast<const BYTE*>(LockResource(loaded)) : nullptr;
    if (!directory) return {};
    const int id = LookupIconIdFromDirectoryEx(const_cast<BYTE*>(directory), TRUE, 256, 256, LR_DEFAULTCOLOR);
    const HRSRC picture = FindResourceW(own, MAKEINTRESOURCEW(id), RT_ICON);
    const HGLOBAL data = picture ? LoadResource(own, picture) : nullptr;
    const auto* bytes = data ? static_cast<const char*>(LockResource(data)) : nullptr;
    // The largest of an icon is a PNG as it stands.
    const std::string_view text(bytes ? bytes : "", bytes ? SizeofResource(own, picture) : 0);
    if (!text.starts_with("\x89PNG") || !WriteText(file, std::string(text))) return {};
    return file.wstring();
}

/// An app that is no package says in the registry what it is called.
bool Register() {
    const std::wstring key = L"Software\\Classes\\AppUserModelId\\" + AppId(), name = ToWide(channel::kAppName), picture = Picture();
    const auto set = [&](const wchar_t* value, const std::wstring& text) {
        return RegSetKeyValueW(HKEY_CURRENT_USER, key.c_str(), value, REG_SZ, text.c_str(), DWORD((text.size() + 1) * sizeof(wchar_t))) == ERROR_SUCCESS;
    };
    return set(L"DisplayName", name) && (picture.empty() || set(L"IconUri", picture));
}

}

struct Notifications::Shown {
    Toast toast;
    toasts::ToastNotification notification{nullptr};
};

Notifications::Notifications(ToWindow toWindow, std::function<void(const Response&)> answered) : toWindow_(std::move(toWindow)), answered_(std::move(answered)) {
    if (!Register()) return;
    try {
        // Those of an app that ended without taking its own away: nobody would hear their answers.
        toasts::ToastNotificationManager::History().Clear(AppId());
        isReady_ = true;
    } catch (const winrt::hresult_error& error) {
        Log("Windows shows no notifications: " + ToUtf8(std::wstring_view(error.message())));
    }
}

Notifications::~Notifications() {
    *isHeard_ = false;
    try {
        if (isReady_) toasts::ToastNotificationManager::History().Clear(AppId());
    } catch (const winrt::hresult_error&) {
        // Windows takes them away itself in a few days.
    }
    if (IsTrial()) RegDeleteTreeW(HKEY_CURRENT_USER, (L"Software\\Classes\\AppUserModelId\\" + AppId()).c_str());
}

std::optional<bool> Notifications::IsAllowed() const {
    if (!isReady_) return std::nullopt;
    try {
        return toasts::ToastNotificationManager::CreateToastNotifier(AppId()).Setting() == toasts::NotificationSetting::Enabled;
    } catch (const winrt::hresult_error&) {
        // Of an app that has shown none yet Windows may know nothing.
        return std::nullopt;
    }
}

bool Notifications::Post(const Toast& toast) {
    if (!isReady_) return false;
    try {
        XmlDocument document;
        document.LoadXml(L"<toast launch=\"open\"><visual><binding template=\"ToastGeneric\"/></visual><actions/></toast>");
        const auto part = [&](const wchar_t* name) { return document.SelectSingleNode(name).as<XmlElement>(); };
        const auto add = [&](const XmlElement& to, const wchar_t* name, std::initializer_list<std::pair<const wchar_t*, std::wstring>> attributes) {
            XmlElement one = document.CreateElement(name);
            for (const auto& [key, value] : attributes) one.SetAttribute(key, value);
            to.AppendChild(one);
            return one;
        };
        const XmlElement binding = part(L"//binding"), actions = part(L"//actions");
        add(binding, L"text", {}).InnerText(ToWide(toast.title));
        // Of a long one Windows shows the beginning; the window has all of it.
        if (!toast.text.empty()) add(binding, L"text", {}).InnerText(ToWide(toast.text));
        add(binding, L"text", {{L"placement", L"attribution"}}).InnerText(ToWide(toast.place));
        if (toast.takesReply) add(actions, L"input", {{L"id", kReply}, {L"type", L"text"}, {L"placeHolderContent", L"Your answer"}});
        const size_t most = kMostActions - (toast.takesReply ? 1 : 0);
        for (size_t index = 0; index < std::min(toast.choices.size(), most); ++index)
            add(actions, L"action", {{L"content", ToWide(toast.choices[index])}, {L"arguments", kChoice + std::to_wstring(index)}});
        if (toast.takesReply) add(actions, L"action", {{L"content", L"Send"}, {L"arguments", kReply}, {L"hint-inputId", kReply}});

        auto shown = std::make_unique<Shown>(Shown{toast, toasts::ToastNotification(document)});
        // Told on a thread of Windows'.
        const auto tell = [toWindow = toWindow_, isHeard = isHeard_, this](Response response) {
            toWindow([isHeard, this, response = std::move(response)] {
                if (!*isHeard) return;
                shown_.erase({response.toast.host, response.toast.id});
                answered_(response);
            });
        };
        shown->notification.Activated([toast, tell](const auto&, const winrt::Windows::Foundation::IInspectable& about) {
            const auto activated = about.as<toasts::ToastActivatedEventArgs>();
            const std::wstring argument(activated.Arguments());
            Response response{Response::Kind::Opened, toast, {}};
            if (argument == kReply) {
                if (const auto written = activated.UserInput().TryLookup(kReply)) response.text = Trim(ToUtf8(std::wstring(winrt::unbox_value_or<winrt::hstring>(written, L""))));
                // Nothing written is nothing answered.
                if (!response.text.empty()) response.kind = Response::Kind::Answered;
            } else if (argument.starts_with(kChoice)) {
                const size_t index = size_t(_wtoi(argument.c_str() + wcslen(kChoice)));
                if (index < toast.choices.size()) response.text = toast.choices[index], response.kind = Response::Kind::Answered;
            }
            tell(std::move(response));
        });
        shown->notification.Dismissed([toast, tell](const auto&, const toasts::ToastDismissedEventArgs& about) {
            // One that only went into Windows' list is still there.
            if (about.Reason() == toasts::ToastDismissalReason::UserCanceled) tell({Response::Kind::Dismissed, toast, {}});
        });
        // In Windows' list only: a trial does not come up where the user works.
        shown->notification.SuppressPopup(IsTrial());
        toasts::ToastNotificationManager::CreateToastNotifier(AppId()).Show(shown->notification);
        shown_[{toast.host, toast.id}] = std::move(shown);
        return true;
    } catch (const winrt::hresult_error& error) {
        Log("a notification could not be shown: " + ToUtf8(std::wstring_view(error.message())));
        return false;
    }
}

void Notifications::Remove(const std::string& host, uint64_t id) {
    const auto found = shown_.find({host, id});
    if (found == shown_.end()) return;
    try {
        toasts::ToastNotificationManager::CreateToastNotifier(AppId()).Hide(found->second->notification);
    } catch (const winrt::hresult_error&) {
        // It went by itself.
    }
    shown_.erase(found);
}

void Notifications::RemoveOf(const std::string& host) {
    std::vector<uint64_t> ids;
    for (const auto& [key, one] : shown_)
        if (key.first == host) ids.push_back(key.second);
    for (const uint64_t id : ids) Remove(host, id);
}

}
