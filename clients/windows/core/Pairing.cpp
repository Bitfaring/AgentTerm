#include "Pairing.h"

#include <charconv>

#include "Channel.h"
#include "Text.h"

namespace agentterm {

std::string PairingInfo::Link() const {
    std::string link = std::string(channel::kLinkScheme) + "://pair?host=" + UrlEncode(routes.front().host) + "&port=" + std::to_string(port) + "&code=" + UrlEncode(code) + "&name=" + UrlEncode(name);
    // Left out for Tailscale: a link of an earlier release says none.
    if (routes.front().way != RemoteWay::Tailscale) link += "&way=" + WayId(routes.front().way);
    for (size_t i = 1; i < routes.size(); ++i) link += "&also=" + UrlEncode(WayId(routes[i].way) + ":" + routes[i].host);
    return link;
}

std::optional<PairingInfo> PairingInfo::Of(std::string_view link) {
    const std::string text = Trim(link);
    const size_t colon = text.find("://");
    const size_t question = text.find('?');
    if (colon == std::string::npos || question == std::string::npos || question < colon || !channel::IsLinkScheme(text.substr(0, colon))) return std::nullopt;
    std::string place = text.substr(colon + 3, question - colon - 3);
    if (place.ends_with('/')) place.pop_back();
    if (place != "pair") return std::nullopt;

    PairingInfo info;
    std::string host;
    RemoteWay way = RemoteWay::Tailscale;
    std::vector<Route> others;
    for (const std::string& item : Split(std::string_view(text).substr(question + 1), '&')) {
        const size_t equals = item.find('=');
        if (equals == std::string::npos) continue;
        const std::string name = item.substr(0, equals), value = UrlDecode(std::string_view(item).substr(equals + 1));
        if (name == "host") {
            host = value;
        } else if (name == "port") {
            const auto [end, error] = std::from_chars(value.data(), value.data() + value.size(), info.port);
            if (error != std::errc() || end != value.data() + value.size()) return std::nullopt;
        } else if (name == "code") {
            info.code = value;
        } else if (name == "name") {
            info.name = value;
        } else if (name == "way") {
            // A way this release does not know is not taken for another.
            const auto known = WayOf(value);
            if (!known) return std::nullopt;
            way = *known;
        } else if (name == "also") {
            const size_t split = value.find(':');
            const auto known = split == std::string::npos ? std::nullopt : WayOf(value.substr(0, split));
            if (known && split + 1 < value.size()) others.push_back({*known, value.substr(split + 1)});
        }
    }
    if (host.empty() || info.port == 0 || info.code.empty()) return std::nullopt;
    if (info.name.empty()) info.name = host;
    info.routes.push_back({way, host});
    info.routes.insert(info.routes.end(), others.begin(), others.end());
    return info;
}

}
