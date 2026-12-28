#include <algorithm>

#include "Channel.h"
#include "Files.h"
#include "Log.h"
#include "Server.h"
#include "Text.h"
#include "UserPrograms.h"
#include "WebSocket.h"

namespace agentterm {

namespace {
std::filesystem::path SettingsFile() { return StateDirectory() / "settings.json"; }
std::filesystem::path FoldersFile() { return StateDirectory() / "folders.json"; }
std::filesystem::path TabsFile() { return StateDirectory() / "tabs.json"; }

/// Reads a file with `read`. Where it was put, when it could not be: it is not written over.
std::optional<std::string> Load(const std::filesystem::path& file, const std::string& what, const std::function<void(const Json&)>& read) {
    const auto text = ReadText(file);
    if (!text) return std::nullopt;
    try {
        read(Json::parse(*text));
        return std::nullopt;
    } catch (const std::exception&) {
        const auto aside = SetAside(file);
        return what + "\n" + FromPath(aside.value_or(file));
    }
}
}

std::vector<std::string> Server::LoadSettings() {
    std::vector<std::string> aside;
    const auto load = [&](const std::filesystem::path& file, const std::string& what, const std::function<void(const Json&)>& read) {
        if (auto one = Load(file, what, read)) aside.push_back(std::move(*one));
    };
    load(FoldersFile(), "folders", [&](const Json& json) { json.get_to(folders_); });
    load(TabsFile(), "tabs", [&](const Json& json) { json.get_to(tabs_); });
    load(SettingsFile(), "settings", [&](const Json& json) {
        const auto options = Optional<KeepAwakeOptions>(json, "keepAwakeOptions").value_or(KeepAwakeOptions{});
        awake_.Restore(Optional<bool>(json, "keepAwake").value_or(false), options);
        isLoginChosen_ = Optional<bool>(json, "startAtLoginChosen").value_or(false);
        shell_ = Optional<ShellSettings>(json, "shell").value_or(ShellSettings{});
    });

    // On by default in the released app, until the user has chosen. A development build is moved
    // and built again all the time: there it is only offered.
    if (login_ && channel::kIsRelease && !isLoginChosen_ && login_->Set(true) == ERROR_SUCCESS) {
        isLoginChosen_ = true;
        SaveSettings();
    }
    if (login_ && channel::kIsRelease) login_->Refresh();
    return aside;
}

void Server::SaveSettings() {
    const Json json = {{"keepAwake", awake_.IsOn()}, {"keepAwakeOptions", awake_.Options()}, {"startAtLoginChosen", isLoginChosen_}, {"shell", shell_}};
    if (!WriteText(SettingsFile(), Dump(json, 2))) Log("the settings could not be saved");
}

Message Server::ShellMessage() const {
    // Looked for in every folder of the user's path: not anew for each of the apps that sign in.
    constexpr double kFresh = 10;
    auto& [at, said] = shellSaid_;
    if (!said || Now() - at > kFresh) said = Message{"shellSettings", {{"loginShell", DefaultShell()}, {"shells", AvailableShells()}}}, at = Now();
    said->body["_0"] = shell_;
    return *said;
}

void Server::SetShell(Client& client, const ShellSettings& settings) {
    if (settings.program && !IsProgram(*settings.program)) return SendError(client, *settings.program + " is not a program that can be run: the shell was not changed.");
    shell_ = settings;
    SaveSettings();
    Broadcast(ShellMessage());
}

void Server::SetStartAtLogin(Client& client, bool isOn) {
    if (!login_) return;
    isLoginChosen_ = true;
    SaveSettings();
    if (const DWORD error = login_->Set(isOn)) SendError(client, std::string(isOn ? "Could not set the host to start at login: " : "Could not stop the host from starting at login: ") + ErrorWords(error));
    // To everyone, and as it is now: also when it could not be changed.
    loginSaid_ = login_->IsOn();
    KeepRunning(*loginSaid_);
    Broadcast(Message::Of("startAtLogin", *loginSaid_));
}

void Server::SetTabs(const Client& client, const TabLayout& tabs) {
    if (tabs == tabs_) return;
    tabs_ = tabs;
    if (!WriteText(TabsFile(), Dump(Json(tabs_)))) Log("the tabs could not be saved");
    // The sender has it already.
    Broadcast(Message::Of("tabLayout", tabs_), &client);
}

void Server::AddFolder(Client& client, const std::string& path) {
    const std::string folder = NormalizedPath(path);
    if (!IsFolder(folder)) return SendError(client, "not a folder: " + path);
    if (std::any_of(folders_.begin(), folders_.end(), [&](const std::string& one) { return SameIgnoringCase(one, folder); })) return;
    folders_.push_back(folder);
    FoldersChanged();
}

void Server::RemoveFolder(const std::string& path) {
    if (std::erase(folders_, path) > 0) FoldersChanged();
}

void Server::MoveFolder(const std::string& path, const std::optional<std::string>& before) {
    if (path == before || std::find(folders_.begin(), folders_.end(), path) == folders_.end()) return;
    auto moved = folders_;
    std::erase(moved, path);
    moved.insert(before ? std::find(moved.begin(), moved.end(), *before) : moved.end(), path);
    if (moved == folders_) return;
    folders_ = std::move(moved);
    FoldersChanged();
}

void Server::FoldersChanged() {
    if (!WriteText(FoldersFile(), Dump(Json(folders_)))) Log("the folders could not be saved");
    Broadcast(Message::Of("folders", folders_));
}

}
