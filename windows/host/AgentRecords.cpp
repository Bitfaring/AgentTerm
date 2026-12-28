#include "AgentRecords.h"

#include <windows.h>

#include <algorithm>
#include <fstream>
#include <functional>
#include <set>

#include "Files.h"
#include "StatusLine.h"
#include "Text.h"
#include "UserPrograms.h"

namespace agentterm {

namespace fs = std::filesystem;

namespace {

/// Files grow to many megabytes: only an end of them is read.
constexpr size_t kHead = 256 * 1024, kTitleTail = 64 * 1024, kUsageTail = 768 * 1024, kPromptsTail = 2 * 1024 * 1024;
/// A conversation's file may be a moment older than its session.
constexpr double kSlack = 5;

std::string ReadEnd(const fs::path& file, size_t most, bool isTail) {
    std::ifstream in(file, std::ios::binary | std::ios::ate);
    if (!in) return {};
    const size_t size = size_t(in.tellg()), count = std::min(size, most);
    in.seekg(isTail ? std::streamoff(size - count) : 0);
    std::string text(count, '\0');
    in.read(text.data(), std::streamsize(count));
    text.resize(size_t(in.gcount()));
    return text;
}

/// The JSON lines that hold `needle`, until `each` says it has what it looks for. One cut off by the
/// end that was read is no JSON, and passed over.
void EachLine(const std::string& text, std::string_view needle, bool isNewestFirst, const std::function<bool(const Json&)>& each) {
    size_t at = isNewestFirst ? text.rfind(needle) : text.find(needle);
    while (at != std::string::npos) {
        const size_t before = text.rfind('\n', at), start = before == std::string::npos ? 0 : before + 1, end = std::min(text.find('\n', at), text.size());
        if (const auto line = ParseJson(std::string_view(text).substr(start, end - start)); line && line->is_object() && each(*line)) return;
        if (isNewestFirst) at = start == 0 ? std::string::npos : text.rfind(needle, start - 1);
        else at = text.find(needle, end);
    }
}

const Json& PartIn(const Json& json, const char* key) {
    static const Json kNothing;
    if (!json.is_object()) return kNothing;
    const auto found = json.find(key);
    return found == json.end() ? kNothing : *found;
}

std::optional<std::string> TextIn(const Json& json, const char* key) {
    const Json& part = PartIn(json, key);
    return part.is_string() && !part.get_ref<const std::string&>().empty() ? std::optional(part.get<std::string>()) : std::nullopt;
}

std::optional<double> NumberIn(const Json& json, const char* key) {
    const Json& part = PartIn(json, key);
    return part.is_number() ? std::optional(part.get<double>()) : std::nullopt;
}

std::optional<int64_t> WholeIn(const Json& json, const char* key) {
    const auto number = NumberIn(json, key);
    return number ? std::optional(int64_t(*number)) : std::nullopt;
}

/// One line, with single spaces, short enough for a row of a list.
std::string Cleaned(const std::string& title) {
    std::string clean;
    for (const char sign : title) {
        if (!isspace(uint8_t(sign))) clean += sign;
        else if (!clean.empty() && clean.back() != ' ') clean += ' ';
    }
    clean = Trim(clean);
    return Length(clean) > 140 ? Prefix(clean, 140) + "…" : clean;
}

/// One that can be told to an agent on its command line.
bool IsPlainId(const std::string& id) {
    return !id.empty() && id.size() <= 128 && id[0] != '-' && std::all_of(id.begin(), id.end(), [](char sign) { return isalnum(uint8_t(sign)) || sign == '-' || sign == '_' || sign == '.'; });
}

double SecondsOf(const FILETIME& time) {
    const uint64_t ticks = uint64_t(time.dwHighDateTime) << 32 | time.dwLowDateTime;
    // From 1601, in tenths of a microsecond.
    return double(ticks) / 1e7 - 11'644'473'600.0;
}

/// "2026-11-20T01:02:03.123Z", or with "+07:00" at its end.
std::optional<double> DateIn(const std::string& text) {
    std::tm day{};
    double seconds = 0;
    int length = 0;
    if (sscanf_s(text.c_str(), "%4d-%2d-%2dT%2d:%2d:%lf%n", &day.tm_year, &day.tm_mon, &day.tm_mday, &day.tm_hour, &day.tm_min, &seconds, &length) != 6) return std::nullopt;
    day.tm_year -= 1900, day.tm_mon -= 1;
    const std::string zone = text.substr(size_t(length));
    int hours = 0, minutes = 0;
    if (zone != "Z" && sscanf_s(zone.c_str(), "%3d:%2d", &hours, &minutes) != 2) return std::nullopt;
    const int64_t began = _mkgmtime64(&day);
    if (began < 0) return std::nullopt;
    return double(began) + seconds - (hours * 60 + (zone.starts_with('-') ? -minutes : minutes)) * 60;
}

double TouchedAt(const fs::path& file) {
    WIN32_FILE_ATTRIBUTE_DATA data;
    return GetFileAttributesExW(file.c_str(), GetFileExInfoStandard, &data) ? SecondsOf(data.ftLastWriteTime) : 0;
}

double BeganAt(const fs::path& file) {
    WIN32_FILE_ATTRIBUTE_DATA data;
    if (!GetFileAttributesExW(file.c_str(), GetFileExInfoStandard, &data)) return 0;
    return SecondsOf(data.ftCreationTime);
}

/// What the user wrote, of a line of Claude Code's: not its commands, which are written in tags.
std::optional<std::string> ClaudePrompt(const Json& line) {
    if (TextIn(line, "type") != "user" || PartIn(line, "isMeta") == true || PartIn(line, "isSidechain") == true) return std::nullopt;
    const Json& content = PartIn(PartIn(line, "message"), "content");
    std::optional<std::string> text;
    if (content.is_string()) text = content.get<std::string>();
    if (content.is_array())
        for (const Json& part : content)
            if (!text && TextIn(part, "type") == "text") text = TextIn(part, "text");
    if (!text || Trim(*text).empty() || Trim(*text).starts_with('<')) return std::nullopt;
    return text;
}

SessionUsage ClaudeUsage(const std::string& text) {
    SessionUsage usage;
    EachLine(text, "\"usage\"", true, [&](const Json& line) {
        const Json& message = PartIn(line, "message");
        const Json& used = PartIn(message, "usage");
        // Sub-agents have a context of their own.
        if (PartIn(line, "isSidechain") == true || !used.is_object() || TextIn(message, "model") == "<synthetic>") return false;
        const int64_t sent = WholeIn(used, "input_tokens").value_or(0) + WholeIn(used, "cache_read_input_tokens").value_or(0) + WholeIn(used, "cache_creation_input_tokens").value_or(0);
        if (sent <= 0) return false;
        usage.model = TextIn(message, "model");
        usage.contextTokens = sent;
        return true;
    });
    return usage;
}

SessionUsage CodexUsage(const std::string& text) {
    SessionUsage usage;
    EachLine(text, "\"token_count\"", true, [&](const Json& line) {
        const Json& payload = PartIn(line, "payload");
        if (TextIn(payload, "type") != "token_count") return false;
        if (const Json& info = PartIn(payload, "info"); !usage.contextTokens && info.is_object()) {
            usage.contextTokens = WholeIn(PartIn(info, "last_token_usage"), "total_tokens");
            usage.contextWindow = WholeIn(info, "model_context_window");
        }
        if (usage.limits.empty())
            for (const char* key : {"primary", "secondary"}) {
                const Json& limit = PartIn(PartIn(payload, "rate_limits"), key);
                const auto used = NumberIn(limit, "used_percent");
                const auto minutes = WholeIn(limit, "window_minutes");
                if (used && minutes) usage.limits.push_back({int(*minutes), *used, NumberIn(limit, "resets_at")});
            }
        return usage.contextTokens && !usage.limits.empty();
    });
    EachLine(text, "\"turn_context\"", true, [&](const Json& line) {
        const Json& payload = PartIn(line, "payload");
        usage.model = TextIn(payload, "model");
        usage.effort = TextIn(payload, "effort");
        return usage.model.has_value();
    });
    // Before the first reply it only says how large its window is.
    if (!usage.contextWindow)
        EachLine(text, "\"session_meta\"", true, [&](const Json& line) {
            const auto window = WholeIn(PartIn(line, "payload"), "context_window");
            if (!window || *window <= 0) return false;
            usage.contextWindow = window;
            if (!usage.contextTokens) usage.contextTokens = 0;
            return true;
        });
    return usage;
}

SessionUsage CopilotUsage(const std::string& text) {
    SessionUsage usage;
    EachLine(text, "session.usage_record", true, [&](const Json& line) {
        const Json& used = PartIn(PartIn(line, "data"), "usage");
        if (TextIn(line, "type") != "session.usage_record" || !used.is_object()) return false;
        usage.model = TextIn(used, "modelDisplayName");
        if (!usage.model) usage.model = TextIn(used, "model");
        usage.effort = TextIn(used, "reasoningEffort");
        usage.contextTokens = WholeIn(used, "inputTokens");
        usage.contextWindow = WholeIn(used, "maxPromptTokens");
        return true;
    });
    // Before the first reply it only says which model it is to use.
    if (!usage.model)
        EachLine(text, "session.model_change", true, [&](const Json& line) {
            const Json& data = PartIn(line, "data");
            usage.model = TextIn(data, "newModel");
            if (usage.model) usage.effort = TextIn(data, "reasoningEffort");
            return usage.model.has_value();
        });
    EachLine(text, "totalPremiumRequests", true, [&](const Json& line) { return (usage.premiumRequests = NumberIn(PartIn(line, "data"), "totalPremiumRequests")).has_value(); });
    return usage;
}

SessionUsage AntigravityUsage(const std::string& text) {
    SessionUsage usage;
    EachLine(text, "\"input_tokens\"", true, [&](const Json& line) {
        const auto sent = WholeIn(line, "input_tokens");
        if (!sent || *sent <= 0) return false;
        usage.contextTokens = *sent + WholeIn(line, "cache_read_tokens").value_or(0);
        return true;
    });
    // It names the level only as the end of its model's id ("gemini-4-hydrogen-medium").
    EachLine(text, "\"model\"", true, [&](const Json& line) {
        const auto model = TextIn(line, "model");
        if (!model) return false;
        const std::string last = model->substr(model->rfind('-') + 1);
        for (const char* level : {"minimal", "low", "medium", "high", "xhigh", "max"})
            if (last == level) usage.effort = last;
        return true;
    });
    return usage;
}

/// What the user wrote, of the first line of a transcript, where it stands between tags.
std::optional<std::string> AntigravityPrompt(const Json& line) {
    auto text = TextIn(line, "content");
    if (TextIn(line, "type") != "USER_INPUT" || !text) return std::nullopt;
    constexpr std::string_view kStart = "<USER_REQUEST>", kEnd = "</USER_REQUEST>";
    if (const size_t start = text->find(kStart), end = text->find(kEnd); start != std::string::npos && end != std::string::npos && end > start) text = text->substr(start + kStart.size(), end - start - kStart.size());
    return Trim(*text).empty() ? std::nullopt : text;
}

}

std::optional<SessionUsage> AgentRecords::UsageIn(const std::string& agent, const std::string& text) {
    SessionUsage usage = agent == "claude" ? ClaudeUsage(text) : agent == "codex" ? CodexUsage(text) : agent == "copilot" ? CopilotUsage(text) : agent == "agy" ? AntigravityUsage(text) : SessionUsage{};
    if (usage.IsEmpty()) return std::nullopt;
    return usage;
}

std::string AgentRecords::ClaudeProjectName(const std::string& folder) {
    std::wstring name = ToPath(folder).wstring();
    for (wchar_t& sign : name)
        if (sign >= 128 || !isalnum(int(sign))) sign = L'-';
    return ToUtf8(name);
}

std::optional<std::string> AgentRecords::ResumedIn(const std::optional<std::string>& command) {
    const auto agent = AgentOfCommand(command);
    if (!agent) return std::nullopt;
    std::vector<std::string> words;
    for (std::string& word : Split(Trim(*command), ' '))
        if (!word.empty()) words.push_back(std::move(word));
    std::optional<std::string> found;
    if (*agent == "codex" && words.size() > 2 && words[1] == "resume") found = words[2];
    if (*agent == "claude" || *agent == "copilot")
        for (size_t index = 1; index < words.size() && !found; ++index) {
            if ((words[index] == "--resume" || (words[index] == "-r" && *agent == "claude")) && index + 1 < words.size()) found = words[index + 1];
            if (words[index].starts_with("--resume=")) found = words[index].substr(9);
        }
    if (*agent == "agy")
        for (size_t index = 1; index < words.size() && !found; ++index) {
            if (words[index] == "--conversation" && index + 1 < words.size()) found = words[index + 1];
            if (words[index].starts_with("--conversation=")) found = words[index].substr(15);
        }
    return found && IsPlainId(*found) ? found : std::nullopt;
}

std::map<SessionId, AgentRecords::Conversation> AgentRecords::Assign(const std::vector<Running>& sessions, const std::vector<Conversation>& conversations) {
    std::map<SessionId, Conversation> assigned;
    std::set<std::string> taken;
    for (const Running& session : sessions)
        for (const Conversation& one : conversations)
            if (session.conversation == one.id && one.agent == session.agent && !taken.contains(one.id)) {
                assigned[session.id] = one;
                taken.insert(one.id);
            }
    std::vector<Running> oldest = sessions;
    std::stable_sort(oldest.begin(), oldest.end(), [](const Running& a, const Running& b) { return a.createdAt < b.createdAt; });
    for (const Running& session : oldest) {
        if (assigned.contains(session.id)) continue;
        const Conversation* first = nullptr;
        for (const Conversation& one : conversations)
            if (one.agent == session.agent && !taken.contains(one.id) && SameIgnoringCase(one.cwd, session.cwd) && one.startedAt >= session.createdAt - kSlack && (!first || one.startedAt < first->startedAt)) first = &one;
        const Conversation* last = nullptr;
        for (const Conversation& one : conversations)
            if (one.agent == session.agent && !taken.contains(one.id) && SameIgnoringCase(one.cwd, session.cwd) && one.touchedAt >= session.createdAt - kSlack && (!last || one.touchedAt > last->touchedAt)) last = &one;
        if (!first) first = last;
        if (!first) continue;
        assigned[session.id] = *first;
        taken.insert(first->id);
    }
    return assigned;
}

AgentRecords::Kept* AgentRecords::Of(const fs::path& file) {
    std::error_code error;
    const auto modified = fs::last_write_time(file, error);
    if (error) return nullptr;
    const auto size = fs::file_size(file, error);
    if (error) return nullptr;
    Kept& kept = kept_[file];
    if (kept.modified != modified || kept.size != size) kept = {modified, size, std::nullopt, std::nullopt, false};
    kept.look = look_;
    return &kept;
}

std::optional<AgentRecords::Conversation> AgentRecords::Claude(const fs::path& file, const std::string& cwd) {
    const std::string id = ToUtf8(file.stem().wstring());
    if (id.starts_with("agent-") || !IsPlainId(id)) return std::nullopt;
    std::optional<std::string> title;
    // Written again and again: the newest is near the end.
    EachLine(ReadEnd(file, kTitleTail, true), "\"ai-title\"", true, [&](const Json& line) { return (title = TextIn(line, "aiTitle")).has_value(); });
    if (!title) {
        const std::string head = ReadEnd(file, kHead, false);
        EachLine(head, "\"summary\"", false, [&](const Json& line) { return (title = TextIn(line, "summary")).has_value(); });
        if (!title) EachLine(head, "\"user\"", false, [&](const Json& line) { return (title = ClaudePrompt(line)).has_value(); });
    }
    if (!title) return std::nullopt;
    return Conversation{"claude", id, Cleaned(*title), cwd, BeganAt(file), file};
}

std::optional<AgentRecords::Conversation> AgentRecords::Codex(const fs::path& file) {
    const std::string head = ReadEnd(file, kHead, false);
    Json meta;
    EachLine(head, "\"session_meta\"", false, [&](const Json& line) {
        meta = PartIn(line, "payload");
        return true;
    });
    const auto id = TextIn(meta, "id"), cwd = TextIn(meta, "cwd");
    // One an agent started for a part of its work is not the user's.
    if (!id || !cwd || !IsPlainId(*id) || PartIn(meta, "source").contains("subagent")) return std::nullopt;
    std::optional<std::string> title;
    if (const auto prompt = prompts_.find(*id); prompt != prompts_.end()) title = prompt->second;
    if (!title)
        EachLine(head, "\"user_message\"", false, [&](const Json& line) {
            const Json& payload = PartIn(line, "payload");
            return TextIn(payload, "type") == "user_message" && (title = TextIn(payload, "message")).has_value();
        });
    if (!title) return std::nullopt;
    return Conversation{"codex", *id, Cleaned(*title), NormalizedPath(*cwd), BeganAt(file), file};
}

std::optional<AgentRecords::Conversation> AgentRecords::Copilot(const fs::path& folder) {
    const fs::path workspace = folder / "workspace.yaml", events = folder / "events.jsonl";
    std::map<std::string, std::string> fields;
    // Flat "key: value" lines.
    for (const std::string& line : Split(ReplaceAll(ReadText(workspace).value_or(""), "\r", ""), '\n')) {
        const size_t colon = line.find(':');
        if (colon == std::string::npos || line.starts_with(' ')) continue;
        std::string value = Trim(line.substr(colon + 1));
        if (value.size() >= 2 && value.front() == value.back() && (value.front() == '"' || value.front() == '\'')) value = value.substr(1, value.size() - 2);
        fields[line.substr(0, colon)] = value;
    }
    const std::string id = fields["id"].empty() ? ToUtf8(folder.filename().wstring()) : fields["id"];
    if (fields["cwd"].empty() || !IsPlainId(id)) return std::nullopt;
    std::optional<std::string> title = fields["name"];
    if (title->empty()) {
        title.reset();
        EachLine(ReadEnd(events, kHead, false), "\"user.message\"", false, [&](const Json& line) { return (title = TextIn(PartIn(line, "data"), "content")).has_value(); });
    }
    // Before the first message it has no title, but its file names the model already.
    return Conversation{"copilot", id, title ? Cleaned(*title) : std::string(), NormalizedPath(fields["cwd"]), DateIn(fields["created_at"]).value_or(BeganAt(workspace)), events};
}

std::vector<AgentRecords::Conversation> AgentRecords::Antigravity(const std::vector<Running>& sessions) {
    const fs::path root = folders_.gemini / "antigravity-cli", store = root / "conversation_summaries.db";
    std::error_code error;
    if (const auto modified = fs::last_write_time(store, error); !error && modified != antigravityRead_) {
        antigravity_ = antigravity_store::Read(store);
        if (!antigravity_.empty()) antigravityRead_ = modified;
    }
    const fs::path old = root / "cache" / "conversation_metadata.json";
    if (const auto modified = fs::last_write_time(old, error); !error && modified != antigravityOldRead_) antigravityOld_ = antigravity_store::ReadOldList(old), antigravityOldRead_ = modified;
    const auto conversationOf = [&](const std::string& id, const std::string& title, const std::string& folder) {
        const fs::path logs = root / "brain" / ToPath(id) / ".system_generated" / "logs";
        std::error_code ignored;
        // The full one is that without messages cut short.
        const fs::path full = logs / "transcript_full.jsonl", file = fs::exists(full, ignored) ? full : logs / "transcript.jsonl";
        return Conversation{"agy", id, Cleaned(title), folder, BeganAt(file), file, TouchedAt(file)};
    };
    std::vector<Conversation> found;
    std::set<std::string> listed;
    const auto isRunIn = [&](const std::string& folder) { return std::any_of(sessions.begin(), sessions.end(), [&](const Running& one) { return one.agent == "agy" && SameIgnoringCase(one.cwd, folder); }); };
    for (const auto* rows : {&antigravity_, &antigravityOld_})
        for (const antigravity_store::Row& row : *rows) {
            const std::string& title = row.title.empty() ? row.preview : row.title;
            const auto folder = std::find_if(row.folders.begin(), row.folders.end(), isRunIn);
            if (title.empty() || !IsPlainId(row.id) || folder == row.folders.end() || !listed.insert(row.id).second) continue;
            found.push_back(conversationOf(row.id, title, *folder));
        }
    // One its hooks named, which the store may list only once Antigravity ends.
    for (const Running& session : sessions) {
        if (session.agent != "agy" || !session.conversation || listed.contains(*session.conversation) || !IsPlainId(*session.conversation)) continue;
        Conversation one = conversationOf(*session.conversation, "", session.cwd);
        EachLine(ReadEnd(one.file, kHead, false), "\"USER_INPUT\"", false, [&](const Json& line) {
            const auto prompt = AntigravityPrompt(line);
            if (prompt) one.title = Cleaned(*prompt);
            return prompt.has_value();
        });
        if (!one.title.empty()) found.push_back(std::move(one));
    }
    return found;
}

std::optional<std::string> AgentRecords::ConfiguredModel(const std::string& agent) const {
    if (agent == "agy")
        if (const auto settings = ParseJson(ReadText(folders_.gemini / "antigravity-cli" / "settings.json").value_or(""))) return TextIn(*settings, "model");
    if (agent != "codex") return std::nullopt;
    for (const std::string& line : Split(ReadText(folders_.codex / "config.toml").value_or(""), '\n')) {
        const std::string row = Trim(line);
        // Only what stands before the first table is the agent's own.
        if (row.starts_with('[')) break;
        const size_t equals = row.find('=');
        if (equals == std::string::npos || Trim(row.substr(0, equals)) != "model") continue;
        std::string model = Trim(row.substr(equals + 1));
        while (!model.empty() && (model.front() == '"' || model.front() == '\'')) model.erase(0, 1);
        while (!model.empty() && (model.back() == '"' || model.back() == '\'')) model.pop_back();
        return model.empty() ? std::nullopt : std::optional(model);
    }
    return std::nullopt;
}

std::map<SessionId, AgentRecords::Found> AgentRecords::Look(const std::vector<Running>& sessions) {
    ++look_;
    std::vector<Conversation> conversations;
    std::error_code error;
    const auto keep = [&](const fs::path& file, const std::function<std::optional<Conversation>()>& read) {
        Kept* kept = Of(file);
        if (!kept) return;
        // One without a title gets it from another file than the one it is kept by.
        if (!kept->conversation || kept->conversation->title.empty()) kept->conversation = read();
        if (kept->conversation) conversations.push_back(*kept->conversation);
    };
    double oldest = Now();
    std::set<std::string> claudeFolders;
    bool isCodexRunning = false, isCopilotRunning = false;
    std::set<std::string> known;
    for (const Running& session : sessions) {
        oldest = std::min(oldest, session.createdAt);
        if (session.agent == "claude") claudeFolders.insert(session.cwd);
        if (session.agent == "codex") isCodexRunning = true;
        if (session.agent == "copilot") isCopilotRunning = true;
        if (session.conversation) known.insert(*session.conversation);
    }
    // One not written since the oldest session began is of none of them, but of one gone on with.
    const auto isOf = [&](const fs::directory_entry& entry) {
        std::error_code ignored;
        const auto age = std::chrono::duration<double>(fs::file_time_type::clock::now() - entry.last_write_time(ignored)).count();
        const std::string name = ToUtf8(entry.path().stem().wstring());
        return age <= Now() - oldest + kSlack || std::any_of(known.begin(), known.end(), [&](const std::string& id) { return name.ends_with(id); });
    };
    for (const std::string& folder : claudeFolders)
        for (const auto& entry : fs::directory_iterator(folders_.claude / "projects" / ToPath(ClaudeProjectName(folder)), error))
            if (entry.path().extension() == L".jsonl" && isOf(entry)) keep(entry.path(), [&] { return Claude(entry.path(), folder); });
    if (isCodexRunning) {
        const fs::path history = folders_.codex / "history.jsonl";
        if (const auto modified = fs::last_write_time(history, error); !error && modified != promptsRead_) {
            promptsRead_ = modified;
            prompts_.clear();
            EachLine(ReadEnd(history, kPromptsTail, true), "session_id", false, [&](const Json& line) {
                const auto id = TextIn(line, "session_id"), text = TextIn(line, "text");
                if (id && text) prompts_.try_emplace(*id, *text);
                return false;
            });
        }
        for (const auto& entry : fs::recursive_directory_iterator(folders_.codex / "sessions", fs::directory_options::skip_permission_denied, error))
            if (entry.path().extension() == L".jsonl" && entry.path().filename().wstring().starts_with(L"rollout-") && isOf(entry)) keep(entry.path(), [&] { return Codex(entry.path()); });
    }
    if (isCopilotRunning)
        for (const auto& entry : fs::directory_iterator(folders_.copilot / "session-state", error))
            // Kept by the file its name is in, which is written again when it gets one.
            if (const fs::directory_entry workspace(entry.path() / "workspace.yaml", error); !error && (isOf(workspace) || known.contains(ToUtf8(entry.path().filename().wstring()))))
                keep(workspace.path(), [&] { return Copilot(entry.path()); });

    if (std::any_of(sessions.begin(), sessions.end(), [](const Running& one) { return one.agent == "agy"; }))
        for (Conversation& one : Antigravity(sessions)) conversations.push_back(std::move(one));

    std::map<SessionId, Found> found;
    for (const auto& [id, conversation] : Assign(sessions, conversations)) {
        Kept* kept = Of(conversation.file);
        if (kept && !kept->isUsageRead) {
            kept->usage = UsageIn(conversation.agent, ReadEnd(conversation.file, kUsageTail, true));
            kept->isUsageRead = true;
        }
        const bool isBegun = !conversation.title.empty();
        found[id] = {isBegun ? std::optional(conversation.title) : std::nullopt, isBegun ? std::optional(conversation.id) : std::nullopt, kept ? kept->usage : std::nullopt};
    }
    std::erase_if(kept_, [this](const auto& one) { return one.second.look != look_; });
    // What Claude Code said itself says more: its limits, and how large its context is.
    for (const Running& session : sessions)
        if (session.agent == "claude")
            if (const auto told = ReadText(session.usageFile))
                if (auto usage = status_line::UsageIn(*told)) found[session.id].usage = std::move(usage);
    std::map<std::string, std::optional<std::string>> configured;
    for (const Running& session : sessions) {
        if (const auto read = found.find(session.id); read != found.end() && read->second.usage && read->second.usage->model) continue;
        const auto model = configured.try_emplace(session.agent, ConfiguredModel(session.agent)).first->second;
        if (!model) continue;
        auto& usage = found[session.id].usage;
        if (!usage) usage.emplace();
        usage->model = model;
    }
    return found;
}

}
