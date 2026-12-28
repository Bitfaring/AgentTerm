// What the agents' accounts have left: what each service answers, and which sign-in goes where. As
// clients/Tests/AgentTermHostTests/Agents/AccountUsageTests.swift, with the same answers.
#include "AccountUsage.h"
#include "Test.h"

using namespace agentterm;
using account_usage::World;

namespace {

constexpr double kNow = 1'794'380'000;

/// A world with nothing in it but what a test puts there.
struct Outside {
    std::map<std::string, std::string> credentials, files, programs, variables;
    std::map<std::string, HttpAnswer> answers;
    std::vector<HttpRequest> asked;

    World Make() {
        const auto from = [](std::map<std::string, std::string>& kept) {
            return [&kept](const std::string& name) { return kept.contains(name) ? std::optional(kept[name]) : std::nullopt; };
        };
        return {
            .credential = from(credentials),
            .file = from(files),
            .run = [this](const std::string& program, const std::vector<std::string>&) { return programs.contains(program) ? std::optional(programs[program]) : std::nullopt; },
            .http =
                [this](const HttpRequest& request) {
                    asked.push_back(request);
                    return answers.contains(request.url) ? answers[request.url] : HttpAnswer{};
                },
            .variable = from(variables),
            .claude = "C:/me/.claude",
            .codex = "C:/me/.codex",
            .gemini = "C:/me/.gemini",
            .now = [] { return kNow; },
        };
    }
    AccountUsage Fetch(const std::string& agent) { return account_usage::Fetch(agent, Make()).value(); }
};

std::string Header(const HttpRequest& request, const std::string& name) {
    for (const auto& [key, value] : request.headers)
        if (key == name) return value;
    return "";
}

std::vector<AccountLimit> LimitsOf(const AccountUsage& usage) {
    std::vector<AccountLimit> limits;
    for (const auto& group : usage.groups) limits.insert(limits.end(), group.limits.begin(), group.limits.end());
    return limits;
}

constexpr const char* kClaudeAnswer = R"({"five_hour":{"utilization":56.0,"resets_at":"2026-11-11T11:50:00.351475+00:00"},
 "limits":[
  {"kind":"session","percent":58,"resets_at":"2026-11-11T11:50:00.920147+00:00","scope":null},
  {"kind":"weekly_all","percent":30,"resets_at":"2026-11-13T21:00:00.920164+00:00","scope":null},
  {"kind":"weekly_scoped","percent":41,"resets_at":"2026-11-13T21:00:00.920280+00:00","scope":{"model":{"id":null,"display_name":"Fable"}}}],
 "extra_usage":{"is_enabled":false,"monthly_limit":10000,"used_credits":0.0,"currency":"USD","decimal_places":2}})";

constexpr const char* kCodexAnswer = R"({"plan_type":"plus","email":"me@example.com",
 "rate_limit":{"allowed":true,"limit_reached":false,
   "primary_window":{"used_percent":0,"limit_window_seconds":18000,"reset_after_seconds":8515,"reset_at":1794396857},
   "secondary_window":{"used_percent":97,"limit_window_seconds":604800,"reset_after_seconds":568,"reset_at":1794388910}},
 "code_review_rate_limit":null,"additional_rate_limits":null,
 "credits":{"has_credits":false,"unlimited":false,"balance":0},
 "rate_limit_reset_credits":{"available_count":2,"applicable_available_count":2}})";

}

TEST(ClaudesLimitsAreListedAsItsUsageScreenDoes) {
    const AccountUsage usage = account_usage::ParseClaude(Json::parse(kClaudeAnswer), kNow);
    const auto limits = LimitsOf(usage);
    CHECK_EQUAL(limits.size(), size_t(3));
    CHECK_EQUAL(limits[0].title, "Current session");
    CHECK_EQUAL(limits[1].title, "Current week (all models)");
    CHECK_EQUAL(limits[2].title, "Current week (Fable)");
    CHECK_EQUAL(limits[2].shortTitle, "Week Fable");
    // Claude Code speaks of what is used.
    CHECK_EQUAL(usage.PercentText(limits[0]), "58% used");
    CHECK_EQUAL(int64_t(limits[0].resetsAt.value()), int64_t(1'794'397'800));
    CHECK_EQUAL(usage.notes.at(0).value, "Off");
    CHECK(!usage.problem);
}

TEST(ClaudesOlderAnswerAndExtraUsageAreRead) {
    const AccountUsage usage = account_usage::ParseClaude(Json::parse(R"({"five_hour":{"utilization":62,"resets_at":"2026-09-20T22:20:00.095287+00:00"},"seven_day":{"utilization":48,"resets_at":null},"seven_day_opus":null,"extra_usage":{"is_enabled":true,"monthly_limit":10000,"used_credits":1250,"currency":"USD","decimal_places":2}})"), kNow);
    CHECK_EQUAL(LimitsOf(usage).size(), size_t(2));
    CHECK_EQUAL(LimitsOf(usage)[1].usedPercent, 48.0);
    CHECK_EQUAL(usage.notes.at(0).value, "12.50 USD of 100.00 USD used");
}

TEST(BankedResetsAreCountedOnlyWhereTheyAreReported) {
    const auto notes = [](const char* answer) { return account_usage::ParseClaude(Json::parse(answer), kNow).notes; };
    CHECK(notes(R"({"limits":[{"kind":"session","percent":5}],"cedar_ember":{"eligible":false,"grants":[]}})").empty());
    // One that is paused, one that ended and one that has not begun are not counted.
    const auto some = notes(R"({"limits":[{"kind":"session","percent":5}],"cedar_ember":{"eligible":true,"grants":[
        {"resets_left":2,"starts_at":"2026-11-01T00:00:00Z","ends_at":"2026-12-05T12:00:00Z","paused":false},
        {"resets_left":1,"ends_at":"2026-11-20T12:00:00Z","paused":false},
        {"resets_left":4,"ends_at":"2026-11-30T00:00:00Z","paused":true},
        {"resets_left":8,"ends_at":"2026-11-01T00:00:00Z","paused":false},
        {"resets_left":9,"starts_at":"2027-01-01T00:00:00Z","paused":false}]}})");
    CHECK(some.at(0).value.starts_with("3 available, the first expires 2"));
    CHECK_EQUAL(notes(R"({"limits":[{"kind":"session","percent":5}],"cedar_ember":{"eligible":true,"grants":[]}})").at(0).value, "0 available");
}

TEST(ClaudesPlansAreNamed) {
    CHECK_EQUAL(account_usage::ClaudePlan("max", "default_claude_max_5x").value(), "Max 5x");
    CHECK_EQUAL(account_usage::ClaudePlan("pro", "default_claude_ai").value(), "Pro");
    CHECK(!account_usage::ClaudePlan(std::nullopt, "x"));
}

TEST(ASignInGoesToItsOwnServiceOnly) {
    Outside outside;
    outside.files["C:/me/.claude/.credentials.json"] = R"({"claudeAiOauth":{"accessToken":"tok-claude","refreshToken":"never-used","expiresAt":1794390000000,"subscriptionType":"max","rateLimitTier":"default_claude_max_5x"}})";
    outside.answers["https://api.anthropic.com/api/oauth/usage?cedar_ember=1"] = {200, kClaudeAnswer};
    const AccountUsage usage = outside.Fetch("claude");
    CHECK_EQUAL(usage.plan.value(), "Max 5x");
    CHECK_EQUAL(LimitsOf(usage).size(), size_t(3));
    CHECK_EQUAL(outside.asked.size(), size_t(1));
    CHECK_EQUAL(Header(outside.asked[0], "Authorization"), "Bearer tok-claude");
    CHECK(!outside.asked[0].body);
}

TEST(ASignInThatRanOutIsNotSentAndNeverRenewed) {
    Outside outside;
    outside.files["C:/me/.claude/.credentials.json"] = R"({"claudeAiOauth":{"accessToken":"old","refreshToken":"r","expiresAt":1794370000000,"subscriptionType":"pro"}})";
    outside.credentials["gemini:antigravity-unified"] = R"({"token":{"access_token":"old","refresh_token":"r","expiry":"2026-11-11T00:00:00Z"}})";
    const AccountUsage usage = outside.Fetch("claude");
    CHECK_EQUAL(usage.plan.value(), "Pro");
    CHECK(usage.problem.value().find("renewing") != std::string::npos);
    CHECK(outside.Fetch("agy").problem.value().find("renewing") != std::string::npos);
    CHECK(outside.asked.empty());
}

TEST(ASignInThatWouldBreakAHeaderIsNone) {
    Outside outside;
    outside.files["C:/me/.codex/auth.json"] = R"({"tokens":{"access_token":"tok\r\nHost: elsewhere"}})";
    CHECK(outside.Fetch("codex").problem.value().find("not signed in") != std::string::npos);
    CHECK(outside.asked.empty());
}

TEST(WhyThereAreNoFiguresIsSaidPlainly) {
    Outside nothing;
    CHECK_EQUAL(nothing.Fetch("claude").problem.value(), "Claude Code is not signed in with a claude.ai account on this PC.");
    CHECK_EQUAL(nothing.Fetch("codex").problem.value(), "Codex is not signed in with a ChatGPT account on this PC.");
    CHECK_EQUAL(nothing.Fetch("agy").problem.value(), "Antigravity is not signed in on this PC.");
    CHECK(nothing.Fetch("copilot").problem.value().starts_with("No GitHub sign-in"));
    CHECK(!account_usage::Fetch("pwsh", nothing.Make()));
    Outside outside;
    outside.files["C:/me/.codex/auth.json"] = R"({"tokens":{"access_token":"t"}})";
    CHECK_EQUAL(outside.Fetch("codex").problem.value(), "ChatGPT could not be reached.");
    outside.answers["https://chatgpt.com/backend-api/wham/usage"] = {401, "{}"};
    CHECK_EQUAL(outside.Fetch("codex").problem.value(), "ChatGPT did not accept the sign-in. Send a message in Codex to renew it.");
    outside.answers["https://chatgpt.com/backend-api/wham/usage"] = {429, ""};
    CHECK_EQUAL(outside.Fetch("codex").problem.value(), "ChatGPT asked to slow down. It is tried again shortly.");
}

TEST(CodexsLimitsAreListedAsItsStatusDoes) {
    Outside outside;
    outside.files["C:/me/.codex/auth.json"] = R"({"tokens":{"access_token":"tok-codex","account_id":"acct-1","refresh_token":"never-used"}})";
    outside.answers["https://chatgpt.com/backend-api/wham/usage"] = {200, kCodexAnswer};
    outside.answers["https://chatgpt.com/backend-api/wham/rate-limit-reset-credits"] = {200, R"({"credits":[{"status":"redeemed","expires_at":"2026-11-12T12:00:00Z"},{"status":"available","expires_at":"2026-12-05T12:00:00Z"},{"status":"available","expires_at":"2026-11-20T12:00:00Z"}]})"};
    const AccountUsage usage = outside.Fetch("codex");
    const auto limits = LimitsOf(usage);
    CHECK_EQUAL(usage.plan.value(), "Plus");
    CHECK_EQUAL(limits.size(), size_t(2));
    CHECK_EQUAL(limits[0].title, "5h limit");
    CHECK_EQUAL(limits[1].title, "Weekly limit");
    CHECK_EQUAL(usage.PercentText(limits[1]), "3% left");
    CHECK_EQUAL(limits[1].resetsAt.value(), 1'794'388'910.0);
    CHECK(usage.notes.at(0).value.starts_with("2 available, the first expires 2"));
    CHECK_EQUAL(outside.asked.size(), size_t(2));
    for (const HttpRequest& request : outside.asked) CHECK_EQUAL(Header(request, "ChatGPT-Account-Id"), "acct-1");
}

TEST(CopilotsPremiumRequestsAreListed) {
    Outside outside;
    outside.programs["gh"] = "tok-github\r\n";
    outside.answers["https://api.github.com/copilot_internal/user"] = {200, R"({"copilot_plan":"individual","access_type_sku":"free_engaged_oss_quota","quota_reset_date":"2026-12-01","quota_reset_date_utc":"2026-12-01T00:00:00.000Z",
        "quota_snapshots":{"chat":{"unlimited":true,"percent_remaining":100.0},"completions":{"unlimited":true,"percent_remaining":100.0},
        "premium_interactions":{"unlimited":false,"percent_remaining":98.5,"remaining":1477,"entitlement":1500,"overage_permitted":false,"overage_count":0}}})"};
    const AccountUsage usage = outside.Fetch("copilot");
    CHECK_EQUAL(usage.plan.value(), "Individual, free");
    CHECK_EQUAL(LimitsOf(usage).at(0).detail.value(), "1477 of 1500 left");
    CHECK_EQUAL(LimitsOf(usage).at(0).usedPercent, 1.5);
    CHECK_EQUAL(usage.notes.size(), size_t(2));
    CHECK_EQUAL(Header(outside.asked.at(0), "Authorization"), "token tok-github");
    // One named for Copilot goes before.
    outside.variables["COPILOT_GITHUB_TOKEN"] = "tok-own";
    outside.Fetch("copilot");
    CHECK_EQUAL(Header(outside.asked.at(1), "Authorization"), "token tok-own");
}

TEST(AntigravitysGroupsOfModelsAreListed) {
    Outside outside;
    outside.credentials["gemini:antigravity-unified"] = R"({"token":{"access_token":"tok-google","expiry":"2026-11-12T00:00:00.1234567+07:00"},"auth_method":"consumer"})";
    outside.programs["agy"] = "1.5.12\r\n";
    outside.answers["https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist"] = {200, R"({"cloudaicompanionProject":"p-1","currentTier":{"name":"Free"},"paidTier":{"name":"Google AI Pro"}})"};
    outside.answers["https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary"] = {200, R"({"groups":[{"displayName":"Gemini","buckets":[
        {"bucketId":"w","window":"weekly","displayName":"Weekly Limit Remaining","remainingFraction":0.25,"resetTime":"2026-11-13T00:00:00Z"},
        {"bucketId":"h","window":"5h","remaining":{"remainingFraction":0.5}},
        {"bucketId":"x","window":"5h","disabled":true,"remainingFraction":1}]}]})"};
    const AccountUsage usage = outside.Fetch("agy");
    const auto limits = LimitsOf(usage);
    CHECK_EQUAL(usage.plan.value(), "Google AI Pro");
    CHECK_EQUAL(limits.size(), size_t(2));
    // The short one first.
    CHECK_EQUAL(limits[0].title, "5h limit");
    CHECK_EQUAL(limits[1].title, "Weekly Limit");
    CHECK_EQUAL(limits[1].usedPercent, 75.0);
    // The daily host did not answer; the main one stood in for it.
    CHECK_EQUAL(outside.asked.size(), size_t(3));
    CHECK_EQUAL(Header(outside.asked[0], "User-Agent"), "antigravity/cli/1.5.12 windows/amd64");
    CHECK_EQUAL(outside.asked[2].body.value(), R"({"project":"p-1"})");
}

TEST(AnswersOfAnotherShapeAreAsGoodAsNone) {
    for (const char* text : {"{}", R"({"limits":7,"extra_usage":[],"cedar_ember":"x","rate_limit":[1],"credits":null,"quota_snapshots":[],"groups":{"a":1}})", R"({"limits":[1,{"percent":"many"},{"percent":1e300}],"groups":[{"buckets":[{"remainingFraction":null}]}],"quota_snapshots":{"chat":5},"rate_limit":{"primary_window":{"used_percent":[]}}})"}) {
        const Json body = Json::parse(text);
        for (const AccountUsage& usage : {account_usage::ParseClaude(body, kNow), account_usage::ParseCodex(body, kNow), account_usage::ParseCopilot(body, kNow), account_usage::ParseAntigravity(body, kNow)}) {
            CHECK(usage.groups.empty());
            CHECK(usage.problem.has_value());
        }
    }
}
