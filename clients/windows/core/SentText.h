#pragma once
#include <string>

namespace agentterm {

/// Text sent in place of a person's typing, without the Return that submits it: a long one, or one
/// of several lines, as a paste where the program takes one. As clients/Sources/AgentTermProtocol/Sessions/SentText.swift.
std::string SentText(const std::string& text, bool takesPaste);

}
