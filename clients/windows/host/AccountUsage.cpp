#include "AccountUsage.h"

#include <windows.h>

#include <wincred.h>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <ctime>

#include "AgentFolders.h"
#include "Channel.h"
#include "Files.h"
#include "Programs.h"
#include "Protocol.h"
#include "Text.h"
#include "UserPrograms.h"

namespace agentterm {

namespace account_usage {

namespace {

// The services answer as they like: a field of another kind than expected is as good as none.

const Json& Field(const Json& json, const char* key) {
    static const Json kNothing;
    if (!json.is_object()) return kNothing;
    const auto found = json.find(key);
    return found == json.end() ? kNothing : *found;
}

std::optional<std::string> TextOf(const Json& json) {
    if (!json.is_string() || json.get_ref<const std::string&>().empty()) return std::nullopt;
    return json.get<std::string>();
}

std::optional<double> NumberOf(const Json& json) {
    std::optional<double> number;
    if (json.is_number()) number = json.get<double>();
    if (json.is_string()) {
        const std::string& text = json.get_ref<const std::string&>();
        char* end = nullptr;
        const double read = std::strtod(text.c_str(), &end);
        if (!text.empty() && *end == '\0') number = read;
    }
    return number && std::isfinite(*number) && std::abs(*number) < 1e15 ? number : std::nullopt;
}

bool IsTrue(const Json& json) { return json.is_boolean() && json.get<bool>(); }

std::optional<double> DateOf(const Json& json) {
    if (const auto text = TextOf(json)) return DateIn(*text);
    const auto seconds = NumberOf(json);
    if (!seconds || *seconds <= 0) return std::nullopt;
    // Some services count in milliseconds.
    return *seconds > 1e10 ? *seconds / 1000 : *seconds;
}

/// Each object of a list, and none of what is no list.
std::vector<Json> Entries(const Json& json) {
    std::vector<Json> entries;
    if (json.is_array())
        for (const Json& entry : json)
            if (entry.is_object()) entries.push_back(entry);
    return entries;
}

std::string Capital(std::string text) {
    if (!text.empty()) text[0] = char(std::toupper(uint8_t(text[0])));
    return text;
}

std::string CapitalWords(std::string text) {
    for (size_t at = 0; at < text.size(); ++at)
        if (at == 0 || text[at - 1] == ' ') text[at] = char(std::toupper(uint8_t(text[at])));
    return text;
}

std::string Decimal(double value, int places) {
    char text[64];
    snprintf(text, sizeof text, "%.*f", places, value);
    return text;
}

std::string Whole(double value) { return std::to_string(int64_t(value)); }

/// "20 Nov", as the usage panel writes a day.
std::string Day(double at) {
    const time_t moment = time_t(at);
    tm local{};
    char text[32];
    localtime_s(&local, &moment);
    strftime(text, sizeof text, "%d %b", &local);
    return text;
}

AccountUsage Failed(const std::string& agent, const std::string& problem, const World& world, bool showsRemaining = true) {
    AccountUsage usage{.agent = agent, .showsRemaining = showsRemaining, .fetchedAt = world.now()};
    usage.problem = problem;
    return usage;
}

std::string Problem(int status, const std::string& service, const std::string& signIn) {
    switch (status) {
    case 0: return service + " could not be reached.";
    case 401:
    case 403: return service + " did not accept the sign-in. " + signIn;
    case 429: return service + " asked to slow down. It is tried again shortly.";
    default: return service + " answered with an error (" + std::to_string(status) + ").";
    }
}

/// A sign-in goes into a header: one with a line's end or a space in it is none.
std::optional<std::string> SignIn(const Json& json) {
    auto token = TextOf(json);
    if (token && !std::all_of(token->begin(), token->end(), [](char one) { return one > ' ' && one < 0x7F; })) return std::nullopt;
    return token;
}

HttpRequest Request(const std::string& url, const std::string& authorization, std::vector<std::pair<std::string, std::string>> headers) {
    headers.insert(headers.begin(), {{"Authorization", authorization}, {"Accept", "application/json"}});
    return {.url = url, .headers = std::move(headers)};
}

/// The body of an answer that is one.
std::optional<Json> Body(const HttpAnswer& answer) {
    if (answer.status != 200) return std::nullopt;
    auto body = ParseJson(answer.body);
    return body && body->is_object() ? body : std::nullopt;
}

Json Parsed(const std::optional<std::string>& text) { return text ? ParseJson(*text).value_or(Json()) : Json(); }

// ---- Claude Code

AccountUsage Claude(const World& world) {
    const Json login = Field(Parsed(world.file(world.claude + "/.credentials.json")), "claudeAiOauth");
    const auto token = SignIn(Field(login, "accessToken"));
    if (!token) return Failed("claude", "Claude Code is not signed in with a claude.ai account on this PC.", world, false);
    AccountUsage usage;
    if (const auto expires = DateOf(Field(login, "expiresAt")); expires && *expires <= world.now()) {
        // Claude Code renews it the next time it talks to its service.
        usage = Failed("claude", "Claude Code's sign-in needs renewing. It does that itself with its next message.", world, false);
    } else {
        // The query asks for the part that counts banked limit resets.
        const HttpAnswer answer = world.http(Request("https://api.anthropic.com/api/oauth/usage?cedar_ember=1", "Bearer " + *token, {{"anthropic-beta", "oauth-2025-04-20"}, {"User-Agent", "claude-code/2.1.0"}}));
        const auto body = Body(answer);
        usage = body ? ParseClaude(*body, world.now()) : Failed("claude", Problem(answer.status, "Anthropic", "Send a message in Claude Code to renew it."), world, false);
    }
    usage.plan = ClaudePlan(TextOf(Field(login, "subscriptionType")), TextOf(Field(login, "rateLimitTier")));
    return usage;
}

/// "Limit resets" that are banked: how many, and when the first of them is gone.
std::string Available(double count, const std::vector<double>& expiries) {
    std::string words = Whole(count) + " available";
    if (!expiries.empty()) words += ", the first expires " + Day(*std::min_element(expiries.begin(), expiries.end()));
    return words;
}

// ---- Codex

constexpr const char* kResets = "Limit resets";

AccountUsage Codex(const World& world) {
    const Json tokens = Field(Parsed(world.file(world.codex + "/auth.json")), "tokens");
    const auto token = SignIn(Field(tokens, "access_token"));
    if (!token) return Failed("codex", "Codex is not signed in with a ChatGPT account on this PC.", world);
    std::vector<std::pair<std::string, std::string>> headers{{"originator", "codex_cli_rs"}, {"User-Agent", "codex_cli_rs"}};
    if (const auto account = SignIn(Field(tokens, "account_id"))) headers.push_back({"ChatGPT-Account-Id", *account});
    const HttpAnswer answer = world.http(Request("https://chatgpt.com/backend-api/wham/usage", "Bearer " + *token, headers));
    const auto body = Body(answer);
    if (!body) return Failed("codex", Problem(answer.status, "ChatGPT", "Send a message in Codex to renew it."), world);
    AccountUsage usage = ParseCodex(*body, world.now());
    // Resets that are banked run out: when the first one does is asked for apart.
    const double banked = NumberOf(Field(Field(*body, "rate_limit_reset_credits"), "available_count")).value_or(0);
    if (banked <= 0) return usage;
    const auto credits = Body(world.http(Request("https://chatgpt.com/backend-api/wham/rate-limit-reset-credits", "Bearer " + *token, headers)));
    if (!credits) return usage;
    std::vector<double> expiries;
    for (const Json& credit : Entries(Field(*credits, "credits")))
        if (const auto expires = DateOf(Field(credit, "expires_at")); expires && ToLower(TextOf(Field(credit, "status")).value_or("")) == "available") expiries.push_back(*expires);
    for (AccountUsageNote& note : usage.notes)
        if (note.label == kResets) note.value = Available(banked, expiries);
    return usage;
}

std::vector<AccountLimit> CodexLimits(const Json& source, const std::string& prefix, double now) {
    std::vector<AccountLimit> limits;
    for (const char* key : {"primary_window", "secondary_window"}) {
        const Json& window = Field(source, key);
        const auto used = NumberOf(Field(window, "used_percent"));
        if (!used) continue;
        const std::string label = UsageLimit{.windowMinutes = int(std::clamp(NumberOf(Field(window, "limit_window_seconds")).value_or(0) / 60, 0.0, 1e9))}.Label();
        auto resets = DateOf(Field(window, "reset_at"));
        if (const auto after = NumberOf(Field(window, "reset_after_seconds")); !resets && after) resets = now + *after;
        limits.push_back({.id = prefix + key, .title = (label == "Week" ? "Weekly" : label) + " limit", .shortTitle = label, .usedPercent = *used, .resetsAt = resets});
    }
    return limits;
}

// ---- Copilot CLI

AccountUsage Copilot(const World& world) {
    // Copilot CLI signs in with the GitHub account, as `gh` does.
    std::optional<std::string> token;
    for (const char* name : {"COPILOT_GITHUB_TOKEN", "GH_TOKEN", "GITHUB_TOKEN"})
        if (!token) token = world.variable(name);
    if (!token) token = world.run("gh", {"auth", "token"});
    if (token) token = SignIn(Trim(*token));
    if (!token) return Failed("copilot", "No GitHub sign-in was found. Sign in with `gh auth login` to see Copilot's quota.", world);
    const HttpAnswer answer = world.http(Request("https://api.github.com/copilot_internal/user", "token " + *token,
        {{"Editor-Version", "vscode/1.96.2"}, {"Editor-Plugin-Version", "copilot-chat/0.26.7"}, {"User-Agent", "GitHubCopilotChat/0.26.7"}, {"X-Github-Api-Version", "2025-04-01"}}));
    const auto body = Body(answer);
    return body ? ParseCopilot(*body, world.now()) : Failed("copilot", Problem(answer.status, "GitHub", "Sign in again with `gh auth login`."), world);
}

// ---- Antigravity

/// "1.5.12" of what `agy --version` says.
std::optional<std::string> VersionIn(const std::string& said) {
    const auto lines = Split(Trim(said), '\n');
    const std::string last = lines.empty() ? "" : Trim(lines.back());
    const bool isOne = last.find('.') != std::string::npos && std::isdigit(uint8_t(last.front())) && std::all_of(last.begin(), last.end(), [](char one) { return one == '.' || (one >= '0' && one <= '9'); });
    return isOne ? std::optional(last) : std::nullopt;
}

AccountUsage Antigravity(const World& world) {
    // Its Google sign-in is in the Credential Manager, or in a file where that could not be used.
    Json login;
    for (const char* name : {"gemini:antigravity-unified", "gemini:antigravity"})
        if (!login.is_object()) login = Parsed(world.credential(name));
    if (!login.is_object()) login = Parsed(world.file(world.gemini + "/antigravity-cli/antigravity-oauth-token"));
    const Json holder = Field(login, "token").is_object() ? Field(login, "token") : login;
    const auto token = SignIn(Field(holder, "access_token"));
    if (!token) return Failed("agy", "Antigravity is not signed in on this PC.", world);
    if (const auto expires = DateOf(Field(holder, "expiry")); expires && *expires <= world.now())
        return Failed("agy", "Antigravity's sign-in needs renewing. It does that itself with its next message.", world);
    // Google answers by client: only the CLI's own name gets every group of models.
    const std::string version = VersionIn(world.run("agy", {"--version"}).value_or("")).value_or("1.5.5");
    const auto post = [&](const std::string& url, const Json& body) {
        HttpRequest request = Request(url, "Bearer " + *token, {{"User-Agent", "antigravity/cli/" + version + " windows/amd64"}, {"Content-Type", "application/json"}});
        request.body = Dump(body);
        return world.http(request);
    };
    const std::string base = "https://cloudcode-pa.googleapis.com/v1internal:";
    const HttpAnswer answer = post(base + "loadCodeAssist", {{"metadata", {{"ideType", "ANTIGRAVITY"}, {"platform", "PLATFORM_UNSPECIFIED"}, {"pluginType", "GEMINI"}}}});
    const auto profile = Body(answer);
    if (!profile) return Failed("agy", Problem(answer.status, "Google", "Send a message in Antigravity to renew it."), world);
    const Json& companion = Field(*profile, "cloudaicompanionProject");
    const auto project = companion.is_object() ? TextOf(Field(companion, "id")) : TextOf(companion);
    auto plan = TextOf(Field(Field(*profile, "paidTier"), "name"));
    if (!plan) plan = TextOf(Field(Field(*profile, "currentTier"), "name"));
    const Json body = project ? Json{{"project", *project}} : Json::object();
    AccountUsage usage = Failed("agy", "Google did not report this account's quota.", world);
    // The summary is served by the daily host; the main one stands in for it.
    for (const std::string& host : {std::string("https://daily-cloudcode-pa.googleapis.com/v1internal:"), base})
        if (const auto summary = Body(post(host + "retrieveUserQuotaSummary", body))) {
            usage = ParseAntigravity(*summary, world.now());
            break;
        }
    usage.plan = plan;
    return usage;
}

std::optional<std::string> ReadCredential(const std::string& name) {
    PCREDENTIALW found = nullptr;
    if (!CredReadW(ToWide(name).c_str(), CRED_TYPE_GENERIC, 0, &found)) return std::nullopt;
    const std::string value(reinterpret_cast<const char*>(found->CredentialBlob), found->CredentialBlobSize);
    CredFree(found);
    return value;
}

}

// ---- What they answer

std::optional<std::string> ClaudePlan(const std::optional<std::string>& subscription, const std::optional<std::string>& tier) {
    if (!subscription) return std::nullopt;
    std::string plan = Capital(*subscription);
    // "default_claude_max_5x" names the size of a Max plan.
    const std::string size = tier ? tier->substr(tier->rfind('_') + 1) : "";
    if (size.size() > 1 && size.back() == 'x' && std::all_of(size.begin(), size.end() - 1, [](char one) { return one >= '0' && one <= '9'; })) plan += " " + size;
    return plan;
}

AccountUsage ParseClaude(const Json& body, double now) {
    std::vector<AccountLimit> limits;
    for (const Json& entry : Entries(Field(body, "limits"))) {
        const auto percent = NumberOf(Field(entry, "percent"));
        const std::string kind = TextOf(Field(entry, "kind")).value_or("");
        const std::string id = kind + "-" + std::to_string(limits.size());
        if (!percent) continue;
        const auto model = TextOf(Field(Field(Field(entry, "scope"), "model"), "display_name"));
        const std::string scope = model.value_or(ReplaceAll(kind, "_", " "));
        AccountLimit limit{.id = id, .usedPercent = *percent, .resetsAt = DateOf(Field(entry, "resets_at"))};
        if (kind == "session") limit.title = "Current session", limit.shortTitle = "Session";
        else if (kind == "weekly_all") limit.title = "Current week (all models)", limit.shortTitle = "Week";
        else limit.title = kind.starts_with("weekly") ? "Current week (" + scope + ")" : CapitalWords(scope), limit.shortTitle = model ? "Week " + *model : CapitalWords(scope);
        limits.push_back(std::move(limit));
    }
    if (limits.empty()) {
        // The older shape of the answer.
        constexpr const char* kOlder[][3] = {{"five_hour", "Current session", "Session"}, {"seven_day", "Current week (all models)", "Week"}, {"seven_day_opus", "Current week (Opus)", "Week Opus"}, {"seven_day_sonnet", "Current week (Sonnet)", "Week Sonnet"}};
        for (const auto& [key, title, brief] : kOlder)
            if (const auto percent = NumberOf(Field(Field(body, key), "utilization"))) limits.push_back({.id = key, .title = title, .shortTitle = brief, .usedPercent = *percent, .resetsAt = DateOf(Field(Field(body, key), "resets_at"))});
    }
    std::vector<AccountUsageNote> notes;
    // "Reset for free" in Claude's usage settings. Anthropic reports them only to some kinds of
    // sign-in; where it does not, nothing is said rather than "0".
    if (const Json& resets = Field(body, "cedar_ember"); IsTrue(Field(resets, "eligible"))) {
        double left = 0;
        std::vector<double> expiries;
        for (const Json& grant : Entries(Field(resets, "grants"))) {
            const double count = NumberOf(Field(grant, "resets_left")).value_or(0);
            const auto starts = DateOf(Field(grant, "starts_at")), ends = DateOf(Field(grant, "ends_at"));
            if (IsTrue(Field(grant, "paused")) || count <= 0 || (starts && *starts > now) || (ends && *ends <= now)) continue;
            left += count;
            if (ends) expiries.push_back(*ends);
        }
        notes.push_back({kResets, Available(left, expiries)});
    }
    if (const Json& extra = Field(body, "extra_usage"); extra.is_object()) {
        const int places = int(std::clamp(NumberOf(Field(extra, "decimal_places")).value_or(2), 0.0, 6.0));
        const std::string currency = TextOf(Field(extra, "currency")).value_or("USD");
        const auto money = [&](double minor) { return Decimal(minor / std::pow(10, places), places) + " " + currency; };
        std::string value = "Off";
        if (IsTrue(Field(extra, "is_enabled"))) {
            const auto limit = NumberOf(Field(extra, "monthly_limit"));
            value = money(NumberOf(Field(extra, "used_credits")).value_or(0)) + (limit ? " of " + money(*limit) : "") + " used";
        }
        notes.push_back({"Extra usage", value});
    }
    AccountUsage usage{.agent = "claude", .showsRemaining = false, .notes = std::move(notes), .fetchedAt = now};
    if (limits.empty()) usage.problem = "Anthropic reported no limits for this account.";
    else usage.groups.push_back({.limits = std::move(limits)});
    return usage;
}

AccountUsage ParseCodex(const Json& body, double now) {
    AccountUsage usage{.agent = "codex", .fetchedAt = now};
    const auto add = [&](const std::optional<std::string>& title, const Json& source, const std::string& prefix) {
        if (auto limits = CodexLimits(source, prefix, now); !limits.empty()) usage.groups.push_back({.title = title, .limits = std::move(limits)});
    };
    add(std::nullopt, Field(body, "rate_limit"), "");
    add("Code review", Field(body, "code_review_rate_limit"), "review-");
    for (const Json& extra : Entries(Field(body, "additional_rate_limits"))) {
        const std::string name = TextOf(Field(extra, "limit_name")).value_or(TextOf(Field(extra, "metered_feature")).value_or("Other"));
        add(name, Field(extra, "rate_limit"), name + "-");
    }
    // A limit can be started over early with one of these.
    if (const auto available = NumberOf(Field(Field(body, "rate_limit_reset_credits"), "available_count"))) usage.notes.push_back({kResets, Available(*available, {})});
    const Json& credits = Field(body, "credits");
    if (IsTrue(Field(credits, "unlimited"))) usage.notes.push_back({"Credits", "Unlimited"});
    else if (const auto balance = NumberOf(Field(credits, "balance")); balance && IsTrue(Field(credits, "has_credits"))) usage.notes.push_back({"Credits", *balance == std::round(*balance) ? Whole(*balance) : Decimal(*balance, 2)});
    if (const auto plan = TextOf(Field(body, "plan_type"))) usage.plan = Capital(*plan);
    if (IsTrue(Field(Field(body, "rate_limit"), "limit_reached"))) usage.problem = "A limit is used up. Codex works again when it resets.";
    if (usage.groups.empty()) usage.problem = "ChatGPT reported no limits for this account.";
    return usage;
}

AccountUsage ParseCopilot(const Json& body, double now) {
    AccountUsage usage{.agent = "copilot", .fetchedAt = now};
    auto resets = DateOf(Field(body, "quota_reset_date_utc"));
    if (const auto day = TextOf(Field(body, "quota_reset_date")); !resets && day) resets = DateIn(*day + "T00:00:00Z");
    std::vector<AccountLimit> limits;
    constexpr const char* kKinds[][3] = {{"premium_interactions", "Premium requests", "Premium"}, {"chat", "Chat", "Chat"}, {"completions", "Completions", "Completions"}};
    for (const auto& [key, title, brief] : kKinds) {
        const Json& snapshot = Field(Field(body, "quota_snapshots"), key);
        if (IsTrue(Field(snapshot, "unlimited"))) {
            usage.notes.push_back({title, "Unlimited"});
            continue;
        }
        const auto left = NumberOf(Field(snapshot, "percent_remaining"));
        if (!left) continue;
        auto remaining = NumberOf(Field(snapshot, "remaining"));
        if (!remaining) remaining = NumberOf(Field(snapshot, "quota_remaining"));
        AccountLimit limit{.id = key, .title = title, .shortTitle = brief, .usedPercent = std::max(0.0, 100 - *left), .resetsAt = resets};
        if (const auto entitlement = NumberOf(Field(snapshot, "entitlement")); remaining && entitlement && *entitlement > 0) limit.detail = Whole(*remaining) + " of " + Whole(*entitlement) + " left";
        limits.push_back(std::move(limit));
        if (const auto over = NumberOf(Field(snapshot, "overage_count")); IsTrue(Field(snapshot, "overage_permitted")) && over && *over > 0) usage.notes.push_back({std::string(title) + " beyond the plan", Whole(*over)});
    }
    if (const auto plan = TextOf(Field(body, "copilot_plan"))) usage.plan = Capital(*plan);
    if (const auto sku = TextOf(Field(body, "access_type_sku")); sku && sku->find("free") != std::string::npos) usage.plan = (usage.plan ? *usage.plan + ", " : "") + "free";
    if (limits.empty() && usage.notes.empty()) usage.problem = "GitHub reported no Copilot quota for this account.";
    if (!limits.empty()) usage.groups.push_back({.limits = std::move(limits)});
    return usage;
}

AccountUsage ParseAntigravity(const Json& body, double now) {
    AccountUsage usage{.agent = "agy", .fetchedAt = now};
    const Json& response = Field(body, "response");
    const Json& summary = response.is_object() ? response : Field(body, "summary").is_object() ? Field(body, "summary") : body;
    for (const Json& group : Entries(Field(summary, "groups"))) {
        auto name = TextOf(Field(group, "displayName"));
        if (!name) name = TextOf(Field(group, "name"));
        std::vector<AccountLimit> limits;
        for (const Json& bucket : Entries(Field(group, "buckets"))) {
            auto left = NumberOf(Field(bucket, "remainingFraction"));
            if (!left) left = NumberOf(Field(Field(bucket, "remaining"), "remainingFraction"));
            if (IsTrue(Field(bucket, "disabled")) || !left) continue;
            const std::string window = TextOf(Field(bucket, "window")).value_or("");
            const std::string brief = window == "weekly" ? "Week" : window.empty() ? "Quota" : window;
            const auto shown = TextOf(Field(bucket, "displayName"));
            auto id = TextOf(Field(bucket, "bucketId"));
            if (!id) id = TextOf(Field(bucket, "id"));
            limits.push_back({.id = id.value_or(name.value_or("") + "-" + window), .title = shown ? ReplaceAll(*shown, " Remaining", "") : brief + " limit", .shortTitle = brief, .usedPercent = std::clamp((1 - *left) * 100, 0.0, 100.0), .resetsAt = DateOf(Field(bucket, "resetTime"))});
        }
        // The short limit first, then the week, as every agent lists them.
        std::stable_partition(limits.begin(), limits.end(), [](const AccountLimit& limit) { return limit.shortTitle != "Week"; });
        if (!limits.empty()) usage.groups.push_back({.title = name, .note = TextOf(Field(group, "description")), .limits = std::move(limits)});
    }
    if (usage.groups.empty()) usage.problem = "Google reported no quota for this account.";
    return usage;
}

// ---- Asking

std::optional<AccountUsage> Fetch(const std::string& agent, const World& world) {
    if (agent == "claude") return Claude(world);
    if (agent == "codex") return Codex(world);
    if (agent == "copilot") return Copilot(world);
    if (agent == "agy") return Antigravity(world);
    return std::nullopt;
}

std::optional<World> World::OfThisPc(HttpClient& client, HANDLE stopping) {
    constexpr size_t kLargest = 1024 * 1024;
    constexpr auto kPatience = std::chrono::seconds(15);
    const bool isTrial = Variable("AGENTTERM_HOME") || Variable("AGENTTERM_STATE_DIR");
    std::string standIn;
    if constexpr (!channel::kIsRelease) {
        const auto own = Variable("AGENTTERM_ACCOUNT_SERVICE");
        if (own && own->starts_with("http://127.0.0.1:")) standIn = *own + "/";
    }
    if (isTrial && standIn.empty()) return std::nullopt;

    const AgentFolders folders = AgentFolders::OfUser();
    return World{
        // The user's own, and the programs signed in as they are, are not for a trial.
        .credential = [isTrial](const std::string& name) { return isTrial ? std::nullopt : ReadCredential(name); },
        .file = [](const std::string& path) { return ReadText(ToPath(path)); },
        .run =
            [isTrial, stopping, kPatience](const std::string& program, const std::vector<std::string>& arguments) -> std::optional<std::string> {
            const auto found = isTrial ? std::nullopt : FindProgram(ToWide(program), UserEnvironment());
            if (!found) return std::nullopt;
            std::vector<std::wstring> words;
            for (const std::string& one : arguments) words.push_back(ToWide(one));
            const auto ran = RunLine(*found, CommandLine(*found, words), kPatience, std::nullopt, stopping);
            return ran && ran->status == 0 ? std::optional(ran->output) : std::nullopt;
        },
        .http =
            [&client, standIn](HttpRequest request) {
            constexpr std::string_view kSecure = "https://";
            if (!request.url.starts_with(kSecure)) return HttpAnswer{};
            if (!standIn.empty()) request.url = standIn + request.url.substr(kSecure.size());
            return client.Send(request, kLargest);
        },
        .variable =
            [isTrial](const std::string& name) -> std::optional<std::string> {
            if (isTrial) return std::nullopt;
            const Environment environment = UserEnvironment();
            const auto found = environment.find(ToWide(name));
            return found == environment.end() || found->second.empty() ? std::nullopt : std::optional(ToUtf8(found->second));
        },
        .claude = FromPath(folders.claude),
        .codex = FromPath(folders.codex),
        .gemini = FromPath(folders.gemini),
        .now = Now,
    };
}

}

// ---- Keeping

AccountUsageKeeper::AccountUsageKeeper(Loop& loop, Loop& asking, Fetch fetch, std::function<void()> changed) : loop_(loop), asking_(asking), fetch_(std::move(fetch)), changed_(std::move(changed)) {}

void AccountUsageKeeper::Refresh(const std::set<std::string>& agents, double age) {
    if (!fetch_) return;
    const double now = Now();
    for (const std::string& agent : agents) {
        const auto last = askedAt_.find(agent);
        if (isAsking_.contains(agent) || (last != askedAt_.end() && now - last->second < age)) continue;
        isAsking_.insert(agent);
        askedAt_[agent] = now;
        asking_.Post([this, agent] {
            auto answer = fetch_(agent);
            loop_.Post([this, agent, answer = std::move(answer)] { Answered(agent, answer); });
        });
    }
}

void AccountUsageKeeper::Answered(const std::string& agent, std::optional<AccountUsage> answer) {
    isAsking_.erase(agent);
    if (!answer) return;
    // An answer that failed keeps the figures already known, with their age, and says what went wrong.
    if (const auto known = usage_.find(agent); answer->problem && answer->groups.empty() && known != usage_.end() && !known->second.groups.empty()) {
        AccountUsage kept = known->second;
        kept.problem = answer->problem;
        answer = std::move(kept);
    }
    const auto [found, isNew] = usage_.try_emplace(agent, *answer);
    if (!isNew && found->second == *answer) return;
    found->second = std::move(*answer);
    changed_();
}

std::vector<AccountUsage> AccountUsageKeeper::List() const {
    std::vector<AccountUsage> list;
    for (const auto& [agent, usage] : usage_) list.push_back(usage);
    return list;
}

}
