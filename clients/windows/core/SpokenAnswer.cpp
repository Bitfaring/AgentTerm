#include "SpokenAnswer.h"

#include <algorithm>
#include <regex>
#include <sstream>

#include "Text.h"

namespace agentterm {

namespace {

bool IsWordByte(char c) { return static_cast<unsigned char>(c) >= 0x80 || std::isalnum(static_cast<unsigned char>(c)) || c == '_'; }

/// Takes the marks around "*words*" away; one within a name or a sum is its own.
std::string WithoutEmphasis(const std::string& line, char mark) {
    std::string kept;
    for (size_t at = 0; at < line.size(); ++at) {
        const bool opens = line[at] == mark && (at == 0 || !(IsWordByte(line[at - 1]) || line[at - 1] == mark)) && at + 1 < line.size() && line[at + 1] != ' ' && line[at + 1] != mark;
        const size_t end = opens ? line.find(mark, at + 1) : std::string::npos;
        const bool closes = end != std::string::npos && line[end - 1] != ' ' && (end + 1 == line.size() || !(IsWordByte(line[end + 1]) || line[end + 1] == mark));
        if (!closes) {
            kept += line[at];
            continue;
        }
        kept.append(line, at + 1, end - at - 1);
        at = end;
    }
    return kept;
}

std::string Cells(const std::string& row) {
    std::string said, cell;
    std::istringstream cells(row);
    while (std::getline(cells, cell, '|'))
        if (const std::string words = Trim(cell); !words.empty()) said += (said.empty() ? "" : ", ") + words;
    return said;
}

std::string Said(std::string line) {
    static const std::regex start(R"(^(?:#{1,6}\s+|>\s*|[-*+]\s+)+(?:\[[ xX]\]\s+)?)");
    static const std::regex picture(R"(!\[[^\]]*\]\([^)]*\))");
    static const std::regex link(R"(\[([^\]]+)\]\([^)]*\))");
    static const std::regex address(R"(<?https?://(?:www\.)?([^/\s>)]+)[^\s>)]*>?)");
    static const std::regex marks(R"(\*\*|__|~~|`)");
    // `std::regex` goes as deep as a line is long: a very long one is said as it is.
    constexpr size_t kLongest = 4000;
    if (line.starts_with('|')) line = Cells(line);
    if (line.size() > kLongest) return line;
    line = std::regex_replace(line, start, "");
    line = std::regex_replace(line, picture, "");
    line = std::regex_replace(line, link, "$1");
    line = std::regex_replace(line, address, "$1");
    line = std::regex_replace(line, marks, "");
    return Trim(WithoutEmphasis(WithoutEmphasis(line, '*'), '_'));
}

}

std::vector<std::string> SpokenParagraphs(const std::string& answer) {
    std::vector<std::string> spoken;
    // What closes the code block being passed over.
    std::string fence, line;
    std::istringstream lines(answer);
    while (std::getline(lines, line)) {
        line.erase(0, std::min(line.find_first_not_of(" \t"), line.size()));
        if (!fence.empty()) {
            if (line.starts_with(fence)) fence.clear();
            continue;
        }
        if (line.starts_with("```") || line.starts_with("~~~")) {
            fence = line.substr(0, line.find_first_not_of(line[0]));
            fence = Trim(fence);
            continue;
        }
        const std::string words = Said(line);
        if (std::any_of(words.begin(), words.end(), [](char c) { return c != '_' && IsWordByte(c); })) spoken.push_back(words);
    }
    return spoken;
}

std::string WhyNothingToRead(const std::string& agent, const std::optional<AgentState>& state, const std::optional<AgentLink>& link) {
    if (agent.empty()) return "There is no answer to read: no agent is at work in this tab.";
    if (!state && !(link && link->hooks == true))
        return "AgentTerm has not heard from " + agent + " in this tab, so it does not know its answer. If " + agent + " has answered already, its hooks are missing: install them in Settings > Agent Hooks, then start it again.";
    if (state && state->stopped) return agent + " did not finish (" + agent_stop::Name(*state->stopped) + "), so there is no answer to read.";
    if (state && state->kind == AgentState::Kind::Done) return agent + " is done, but did not tell AgentTerm what it said, so there is nothing to read.";
    return agent + " is not done yet. Its answer can be read once it is.";
}

}
