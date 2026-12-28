#include "DeviceRegistry.h"

#include <algorithm>

#include "Files.h"
#include "Log.h"
#include "Text.h"

namespace agentterm {

static std::string HashOf(std::string_view token) {
    return ToHex(Sha256(AsBytes(token)));
}

DeviceRegistry::DeviceRegistry(std::string localToken, std::filesystem::path file, std::function<double()> now)
    : localToken_(std::move(localToken)), file_(std::move(file)), now_(std::move(now)) {
    if (file_.empty()) return;
    const auto text = ReadText(file_);
    if (!text) return;
    try {
        for (const Json& json : Json::parse(*text)) {
            Record record;
            json.at("id").get_to(record.info.id);
            json.at("name").get_to(record.info.name);
            json.at("tokenHash").get_to(record.tokenHash);
            json.at("pairedAt").get_to(record.info.pairedAt);
            record.info.lastSeenAt = Optional<double>(json, "lastSeenAt");
            record.info.kind = Optional<std::string>(json, "kind");
            records_.push_back(std::move(record));
        }
    } catch (const std::exception&) {
        // Not written over at the next pairing.
        records_.clear();
        setAside_ = SetAside(file_);
    }
}

DeviceRegistry::Code DeviceRegistry::CreateCode() {
    code_ = Code{ToBase64Url(RandomBytes(32)), now_() + kCodeLifetime};
    return *code_;
}

std::optional<std::pair<DeviceInfo, std::string>> DeviceRegistry::Redeem(std::string_view attempt, std::string_view name, std::optional<std::string> kind) {
    if (!code_ || now_() >= code_->expiresAt || !ConstantTimeEquals(attempt, code_->value)) return std::nullopt;
    code_.reset();
    const std::string token = ToBase64Url(RandomBytes(32));
    Record record;
    const Bytes id = RandomBytes(16);
    record.info.id = ToHex(id);
    const std::string trimmed = Trim(name);
    record.info.name = trimmed.empty() ? "iPhone" : Prefix(trimmed, 60);
    record.info.pairedAt = now_();
    record.info.kind = std::move(kind);
    record.tokenHash = HashOf(token);
    records_.push_back(record);
    Save();
    record.info.isConnected = true;
    return std::pair(record.info, token);
}

std::optional<ChannelKey> DeviceRegistry::KeyOf(const std::array<uint8_t, ChannelKey::kIdLength>& id) const {
    if (code_ && now_() < code_->expiresAt)
        if (const ChannelKey key = ChannelKey::OfText(code_->value); key.id == id) return key;
    for (const Record& record : records_) {
        const auto key = ChannelKey::OfTokenHash(record.tokenHash);
        if (key && key->id == id) return key;
    }
    return std::nullopt;
}

std::optional<DeviceRegistry::Identity> DeviceRegistry::Authenticate(std::string_view token, bool isLocal, std::optional<std::string> kind) {
    if (isLocal && ConstantTimeEquals(token, localToken_)) return Identity{};
    const std::string hash = HashOf(token);
    for (Record& record : records_) {
        if (!ConstantTimeEquals(record.tokenHash, hash)) continue;
        record.info.lastSeenAt = now_();
        if (kind) record.info.kind = std::move(kind);
        Save();
        return Identity{record.info.id};
    }
    return std::nullopt;
}

std::vector<DeviceInfo> DeviceRegistry::Devices(const std::set<std::string>& connected) const {
    std::vector<DeviceInfo> devices;
    for (const Record& record : records_) {
        devices.push_back(record.info);
        devices.back().isConnected = connected.contains(record.info.id);
    }
    return devices;
}

bool DeviceRegistry::Revoke(const std::string& id) {
    if (std::erase_if(records_, [&](const Record& record) { return record.info.id == id; }) == 0) return false;
    Save();
    return true;
}

void DeviceRegistry::Save() const {
    if (file_.empty()) return;
    Json all = Json::array();
    for (const Record& record : records_) {
        Json json = record.info;
        json.erase("isConnected");
        json["tokenHash"] = record.tokenHash;
        all.push_back(std::move(json));
    }
    if (!WriteText(file_, Dump(all, 2))) Log("the paired devices could not be saved");
}

}
