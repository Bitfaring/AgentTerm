#pragma once
#include <optional>
#include <string>
#include <string_view>

#include "Bytes.h"
#include "nlohmann/json.hpp"

namespace agentterm {

using Json = nlohmann::json;

/// Text that is no UTF-8 is written with a sign in its place rather than not at all.
inline std::string Dump(const Json& json, int indent = -1) {
    return json.dump(indent, ' ', false, Json::error_handler_t::replace);
}

/// Nothing when it is no JSON.
inline std::optional<Json> ParseJson(std::string_view text) {
    Json json = Json::parse(text, nullptr, false);
    if (json.is_discarded()) return std::nullopt;
    return json;
}

template <typename Value>
std::optional<Value> Optional(const Json& json, const char* key) {
    const auto found = json.find(key);
    if (found == json.end() || found->is_null()) return std::nullopt;
    return found->template get<Value>();
}

template <typename Value>
void SetOptional(Json& json, const char* key, const std::optional<Value>& value) {
    if (value) json[key] = *value;
}

}
