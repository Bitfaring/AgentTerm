#pragma once
#include <string>
#include <vector>

namespace agentterm {

/// What of an agent's answer is read aloud. Agents write Markdown, meant to be looked at: its marks
/// are not said, and code, which nobody can follow by ear, is left out. As the other apps' `SpokenAnswer`.
std::vector<std::string> SpokenParagraphs(const std::string& answer);

}
