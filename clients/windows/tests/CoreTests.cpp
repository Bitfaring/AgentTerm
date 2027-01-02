#include <future>

#include "Channel.h"
#include "Files.h"
#include "Frame.h"
#include "Loop.h"
#include "Pairing.h"
#include "Programs.h"
#include "Protocol.h"
#include "SecureChannel.h"
#include "SpokenAnswer.h"
#include "TabLayout.h"
#include "TabSplit.h"
#include "Test.h"
#include "Text.h"
#include "WebSocket.h"

using namespace agentterm;

// A thread that is not waited for may have something to tell a loop that has gone.
TEST(ALoopThatHasGoneTakesNothing) {
    int done = 0;
    auto held = std::make_shared<int>(1);
    std::optional<Loop::Mailbox> box;
    {
        Loop loop("test");
        box = loop.Box();
        box->Post([&] { ++done; });
        loop.After(std::chrono::hours(1), [held] {});
        loop.Sync([] {});
    }
    box->Post([&] { ++done; });
    CHECK_EQUAL(done, 1);
    // Nor does it keep what was still to come.
    CHECK_EQUAL(held.use_count(), 1L);
}

namespace {

Key32 ToKey(std::string_view hex) {
    const Bytes bytes = *FromHex(hex);
    Key32 key{};
    std::copy(bytes.begin(), bytes.end(), key.begin());
    return key;
}

}

// The vector published for this pattern with cacophony, as NoiseChannelTests.swift has it.
TEST(ChannelIsNoiseAsPublished) {
    const Key32 key = ToKey("54686973206973206d7920417573747269616e20706572737065637469766521");
    const Bytes prologue = *FromHex("4a6f686e2047616c74");
    NoiseHandshake phone(true, key, prologue, ToKey("893e28b9dc6ca8d611ab664754b8ceb7bac5117349a4439a6b0569da977c464a"));
    NoiseHandshake host(false, key, prologue, ToKey("bbdb4cdbd309f1a1f2e1456967fe288cadd6f712d65dc7b7793d5e63da6b375b"));

    const auto first = phone.WriteFirst(*FromHex("4c756477696720766f6e204d69736573"));
    CHECK_EQUAL(ToHex(*first), "ca35def5ae56cec33dc2036731ab14896bc4c75dbb07a61f879f8e3afa4c794479b962b8aff8485742ac32f905ba45369e2465fb59e138a93d67a0d1266b6a54");
    CHECK_EQUAL(ToHex(*host.ReadFirst(*first)), "4c756477696720766f6e204d69736573");
    auto second = host.WriteSecond(*FromHex("4d757272617920526f746862617264"));
    CHECK_EQUAL(ToHex(second->first), "95ebc60d2b1fa672c1f46a8aa265ef51bfe38e7ccb39ec5be34069f144808843d6062704d5a9c422a8e834423f8c1feada7e8d0d910a1a2cd030fb584221e3");
    auto read = phone.ReadSecond(second->first);
    CHECK(read.has_value());

    const std::pair<const char*, const char*> kSaid[] = {
        {"462e20412e20486179656b", "e632c3763d7669067383433197a3baddf146e9e70ad4b4e9e59e0f"},
        {"4361726c204d656e676572", "64c6bee32ea91c8474bb4c21d7a700109ad45af77b29764ba5eb1e"},
        {"4a65616e2d426170746973746520536179", "e2fa0bed0603b62d3ccac2ecabbf3fe33f3e86514909b323361626266cb2471cc8"},
        {"457567656e2042f6686d20766f6e2042617765726b", "0c01dc9cec1fe4ddd692e8dd32188aa351088dc91183639a53b57aa4692b5ebdef8b8ca111"},
    };
    bool isPhone = true;
    for (const auto& [payload, sealed] : kSaid) {
        NoiseChannel& from = isPhone ? read->second : second->second;
        NoiseChannel& to = isPhone ? second->second : read->second;
        CHECK_EQUAL(ToHex(*from.sending.Seal(*FromHex(payload), {})), std::string(sealed));
        CHECK_EQUAL(ToHex(*to.receiving.Open(*FromHex(sealed), {})), std::string(payload));
        isPhone = !isPhone;
    }
}

TEST(GreetingNeedsTheSameKey) {
    const ChannelKey key = ChannelKey::OfText("a code"), other = ChannelKey::OfText("another");
    auto [message, handshake] = greeting::Start(key);
    CHECK(greeting::KeyId(message) == key.id);
    CHECK(!greeting::KeyId(AsBytes("{}")).has_value());
    CHECK(!greeting::Answer(message, other).has_value());
    auto answer = greeting::Answer(message, key);
    CHECK(answer.has_value());
    auto read = handshake.ReadSecond(answer->first);
    CHECK(read.has_value());
    // A token's hash, as the host keeps it, makes the token's key.
    CHECK(ChannelKey::OfTokenHash(ToHex(Sha256(AsBytes("a code"))))->sharedKey == key.sharedKey);

    SecureSender sender(read->second.sending);
    SecureReceiver receiver(answer->second.receiving);
    const std::string longText(300'000, 'x');
    std::optional<SecureReceiver::Message> opened;
    const auto pieces = sender.Seal(AsBytes(longText), true);
    CHECK(pieces.size() > 1);
    for (const Bytes& piece : pieces) CHECK(receiver.Open(piece, opened));
    CHECK(opened && opened->isText && AsText(opened->data) == longText);
    opened.reset();
    CHECK(receiver.Open(sender.Seal(AsBytes("keys"), false).front(), opened));
    CHECK(opened && !opened->isText && AsText(opened->data) == "keys");
    // The same piece twice is refused.
    const Bytes once = sender.Seal(AsBytes("once"), false).front();
    CHECK(receiver.Open(once, opened));
    CHECK(!receiver.Open(once, opened));
}

TEST(FramesAndPieces) {
    const DataFrame frame{DataFrame::Kind::Input, 0x01020304, ToBytes("ls")};
    CHECK_EQUAL(ToHex(frame.Encoded()), "01010203046c73");
    const auto decoded = DataFrame::Decode(frame.Encoded());
    CHECK(decoded && decoded->session == 0x01020304 && AsText(decoded->payload) == "ls");
    CHECK(!DataFrame::Decode(AsBytes("abc")).has_value());
    CHECK(!DataFrame::Decode(AsBytes("\x05" "1234")).has_value());
    const auto tunnel = DataFrame::Decode(DataFrame{DataFrame::Kind::Tunnel, 9, ToBytes("GET")}.Encoded());
    CHECK(tunnel && tunnel->kind == DataFrame::Kind::Tunnel && tunnel->session == 9 && !message_parts::Joiner().Add(*tunnel));

    CHECK(message_parts::Frames(AsBytes("short"), 1).empty());
    const std::string text(message_parts::kLimit * 2 + 10, 'a');
    message_parts::Joiner joiner;
    std::optional<Bytes> whole;
    for (const DataFrame& piece : message_parts::Frames(AsBytes(text), 7)) {
        CHECK(piece.Encoded().size() <= message_parts::kLimit);
        CHECK(!whole);
        whole = joiner.Add(piece);
    }
    CHECK(whole && AsText(*whole) == text);
}

TEST(WebSocketFrames) {
    // The example of RFC 6455.
    CHECK_EQUAL(websocket::AcceptKey("dGhlIHNhbXBsZSBub25jZQ=="), "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=");
    for (const size_t size : {0, 1, 125, 126, 65535, 65536, 100'000}) {
        const std::string text(size, 'z');
        const Bytes sent = websocket::Encode(Opcode::Binary, AsBytes(text), true);
        websocket::Frame frame;
        size_t start = 0;
        for (const size_t cut : {size_t(1), sent.size() / 2, sent.size() - 1}) {
            CHECK(websocket::Decode(ByteView(sent).first(cut), start, 1'000'000, true, frame) == websocket::Parsed::NeedsMore);
            CHECK_EQUAL(start, 0u);
        }
        CHECK(websocket::Decode(sent, start, 1'000'000, true, frame) == websocket::Parsed::Frame);
        CHECK_EQUAL(start, sent.size());
        CHECK(frame.isFinal && frame.opcode == Opcode::Binary && AsText(frame.payload) == text);
        start = 0;
        // A client's must be masked, and no longer than allowed.
        CHECK(websocket::Decode(sent, start, 1'000'000, false, frame) == websocket::Parsed::Invalid);
        if (size > 0) CHECK(websocket::Decode(sent, start, size - 1, true, frame) == websocket::Parsed::Invalid);
    }
}

TEST(PairingLinks) {
    PairingInfo info;
    info.routes = {{RemoteWay::Local, "192.168.1.5"}, {RemoteWay::Local, "my pc.local"}, {RemoteWay::Tailscale, "100.64.0.9"}};
    info.port = 7718;
    info.code = "a-b_c";
    info.name = "Máy & bàn";
    const auto read = PairingInfo::Of(info.Link());
    CHECK(read && read->routes == info.routes && read->port == 7718 && read->code == "a-b_c" && read->name == info.name);
    CHECK(info.Link().find("&way=local") != std::string::npos);

    // A link of an earlier release says no way, which is Tailscale; an extra way not known is left out.
    const auto old = PairingInfo::Of(" agentterm://pair?host=mac.tail.ts.net&port=7717&code=xyz&name=Mac&also=moon%3Ahost\n");
    CHECK(old && old->routes.size() == 1 && old->routes[0].way == RemoteWay::Tailscale);
    CHECK(!PairingInfo::Of("agentterm://pair?host=a&port=1&code=x&way=moon"));
    CHECK(!PairingInfo::Of("agentterm://pair?host=a&port=70000&code=x"));
    CHECK(!PairingInfo::Of("agentterm://pair?host=a&port=1"));
    CHECK(!PairingInfo::Of("https://pair?host=a&port=1&code=x"));
}

TEST(TabsAreArranged) {
    const auto owns = [](const std::string& id) { return IsSessionTab(id); };
    TabLayout tabs;
    tabs.Sync({"s:1:1", "s:2:1", "s:3:1"}, owns);
    tabs.SetPinned("s:3:1", true);
    CHECK((tabs.Order() == std::vector<std::string>{"s:3:1", "s:1:1", "s:2:1"}));
    tabs.MoveBefore("s:2:1", "s:3:1");
    CHECK(tabs.IsPinned("s:2:1"));
    tabs.MoveAfter("s:2:1", "s:1:1");
    CHECK(!tabs.IsPinned("s:2:1"));
    CHECK((tabs.Order() == std::vector<std::string>{"s:3:1", "s:1:1", "s:2:1"}));
    const TabLayout read = Json::parse(R"({"order":["x:9","s:1:1"],"pinned":["x:9"]})").get<TabLayout>();
    TabLayout other = read;
    other.Sync({"s:5:1"}, owns);
    CHECK((other.Order() == std::vector<std::string>{"x:9", "s:5:1"}));
    CHECK((Json(tabs).get<TabLayout>() == tabs));
}

TEST(MessagesAreChecked) {
    const auto accepts = [](std::string_view text) {
        const auto message = Message::Decode(text);
        return message && IsClientMessage(*message);
    };
    CHECK(accepts(R"({"hello":{"token":"t","client":"iPhone","kind":"iphone"}})"));
    CHECK(accepts(R"({"hello":{"token":"t","client":"iPhone"}})"));
    CHECK(accepts(R"({"hello":{"token":"t","client":"Pixel","kind":"android"}})"));
    CHECK(!accepts(R"({"hello":{"token":"t","client":"Pixel","kind":7}})"));
    CHECK(!accepts(R"({"hello":{"client":"iPhone"}})"));
    CHECK(accepts(R"({"attach":{"session":3,"size":{"cols":80,"rows":24},"history":1000}})"));
    CHECK(!accepts(R"({"attach":{"session":-3,"size":{"cols":80,"rows":24}}})"));
    CHECK(!accepts(R"({"attach":{"session":3,"size":{"cols":"80","rows":24}}})"));
    CHECK(accepts(R"({"create":{"_0":{"size":{"cols":80,"rows":24},"cwd":"C:/","requestID":5}}})"));
    CHECK(!accepts(R"({"create":{"_0":{"size":{"cols":80,"rows":24},"cwd":7}}})"));
    CHECK(accepts(R"({"setRemoteWay":{"_0":"local","on":false}})"));
    CHECK(!accepts(R"({"setRemoteWay":{"_0":"moon","on":false}})"));
    const std::string answer = R"({"answer":{"session":3,"to":{"waitingForAnswer":{"_0":{"text":"Which?","choices":["A","B"],"several":true}}},"text":"")";
    CHECK(accepts(answer + "}}") && accepts(answer + R"(,"picked":["A","B"]}})") && accepts(answer + R"(,"picked":null}})"));
    CHECK(!accepts(answer + R"(,"picked":"A"}})") && !accepts(answer + R"(,"picked":["A",1]}})"));
    CHECK(accepts(R"({"list":{}})"));
    CHECK(accepts(R"({"savePicture":{"id":1,"session":3,"data":"/9j/"}})") && !accepts(R"({"savePicture":{"id":1,"session":3}})"));
    CHECK(accepts(R"({"readFile":{"id":2,"session":3,"path":"a.md"}})") && !accepts(R"({"readFile":{"id":2,"session":3,"path":7}})"));
    CHECK(accepts(R"({"openWeb":{"id":3,"port":99999}})") && !accepts(R"({"openWeb":{"id":3,"port":"3000"}})"));
    CHECK(accepts(R"({"tunnelOpen":{"id":4294967295,"port":3000}})") && !accepts(R"({"tunnelOpen":{"id":4294967296,"port":3000}})") && !accepts(R"({"tunnelOpen":{"id":-1,"port":3000}})"));
    CHECK(accepts(R"({"tunnelTook":{"id":9,"bytes":65536}})") && !accepts(R"({"tunnelTook":{"id":9}})"));
    CHECK(accepts(R"({"tunnelClose":{"id":9}})"));
    CHECK(!accepts(R"({"unheardOf":{}})"));
    CHECK(!accepts(R"({"list":{},"used":{}})"));
    CHECK(!accepts("[]"));
    CHECK(!accepts("not json"));
}

TEST(SessionsAreWrittenAsSwiftReadsThem) {
    SessionInfo info;
    info.id = 4;
    info.title = "Shell";
    info.cwd = "C:/Users";
    info.size = {100, 30};
    info.createdAt = 1'700'000'000.75;
    CHECK_EQUAL(Dump(Json(info)), R"({"createdAt":1700000000.75,"cwd":"C:/Users","id":4,"size":{"cols":100,"rows":30},"title":"Shell"})");
    CHECK_EQUAL(info.LayoutId(), "s:4:1700000000");
    info.agent = "claude";
    info.running = false;
    CHECK(Json(info).get<SessionInfo>() == info);
    CHECK((TermSize{0, 5000}.Clamped() == TermSize{2, 1000}));
}

TEST(PathsHaveSlashes) {
    CHECK_EQUAL(NormalizedPath("c:\\Users\\"), "C:/Users");
    CHECK_EQUAL(NormalizedPath("C:/Users/../Windows"), "C:/Windows");
    CHECK_EQUAL(NormalizedPath("d:"), "D:/");
    CHECK_EQUAL(LastPart("C:/Users/me"), "me");
    CHECK_EQUAL(LastPart("C:/"), "C:");
    CHECK_EQUAL(ShortPath("C:/Users/me/code", "C:/Users/me"), "~/code");
    CHECK_EQUAL(ShortPath("C:/Users/meandyou", "C:/Users/me"), "C:/Users/meandyou");
}

TEST(FilesAreWrittenWhole) {
    const auto folder = std::filesystem::temp_directory_path() / ("agentterm-files-" + std::to_string(GetCurrentProcessId()));
    const auto file = folder / L"tệp.json";
    CHECK(WriteText(file, "one"));
    CHECK(WriteText(file, "two"));
    CHECK_EQUAL(ReadText(file).value_or(""), "two");
    const auto aside = SetAside(file);
    CHECK(aside && !std::filesystem::exists(file) && ReadText(*aside) == "two");
    std::filesystem::remove_all(folder);
}

TEST(ArgumentsAreQuoted) {
    CHECK(Quoted(L"plain") == L"plain");
    CHECK(Quoted(L"") == L"\"\"");
    CHECK(Quoted(L"a b\\") == L"\"a b\\\\\"");
    CHECK(Quoted(L"say \"hi\"") == L"\"say \\\"hi\\\"\"");
    const auto ran = Run(L"C:\\Windows\\System32\\cmd.exe", {L"/d", L"/c", L"echo", L"hello"}, std::chrono::seconds(10));
    CHECK(ran && ran->status == 0 && Trim(ran->output) == "hello");
    CHECK(!Run(L"C:\\Windows\\System32\\ping.exe", {L"-n", L"20", L"127.0.0.1"}, std::chrono::milliseconds(300)));
    CHECK(!Run(L"C:\\nothing.exe", {}, std::chrono::seconds(1)));
}

// SPEECH-1: as the other apps' `SpokenAnswerTests`.
TEST(AnAnswerIsReadWithoutItsMarksAndCode) {
    const std::string answer = "## Done\n\nI **fixed** the *login* test in `snake_case_name.swift`, see [the guide](https://example.com/a/b).\n\n- [x] First\n* Second, 2 * 3 * 4\n1. Third\n> Quoted\n---\nMore at https://www.example.com/long/path?x=1";
    CHECK((SpokenParagraphs(answer) == std::vector<std::string>{"Done", "I fixed the login test in snake_case_name.swift, see the guide.", "First", "Second, 2 * 3 * 4", "1. Third", "Quoted", "More at example.com"}));
    CHECK((SpokenParagraphs("Run this:\r\n\r\n```sh\r\nrm -rf build\r\n# not a heading\r\n```\r\n\r\nThen that.\n   ~~~~\n~~~\ncode\n~~~~\nĐã xong.") == std::vector<std::string>{"Run this:", "Then that.", "Đã xong."}));
    CHECK(SpokenParagraphs("```\nonly code\n```").empty());
    CHECK((SpokenParagraphs("Before\n```\ncode") == std::vector<std::string>{"Before"}));
    CHECK((SpokenParagraphs("| Test | Result |\n|---|:-:|\n| unit | passed |") == std::vector<std::string>{"Test, Result", "unit, passed"}));
}

TEST(LoopKeepsOrderAndTime) {
    Loop loop("test");
    std::vector<int> done;
    std::promise<void> last;
    const auto began = std::chrono::steady_clock::now();
    loop.Post([&] { done.push_back(1); });
    loop.After(std::chrono::milliseconds(30), [&] { done.push_back(4); last.set_value(); });
    loop.After(std::chrono::milliseconds(5), [&] { done.push_back(3); });
    loop.Sync([&] { done.push_back(2); });
    last.get_future().wait();
    CHECK(std::chrono::steady_clock::now() - began >= std::chrono::milliseconds(30));
    // What was posted in its order, what was timed in the order of its time. Which of the two comes
    // first is not promised: a busy machine may take longer than 5 ms to get from one line to the next.
    const auto at = [&](int which) { return std::find(done.begin(), done.end(), which) - done.begin(); };
    CHECK_EQUAL(done.size(), size_t(4));
    CHECK(at(1) < at(2) && at(3) < at(4));
}

TEST(ConnectionsTalk) {
    StartSockets();
    std::string problem;
    std::shared_ptr<Connection> served;
    std::promise<std::string> heard, answered;
    std::promise<void> over;
    auto listener = Listener::Listen("127.0.0.1", 0, [&](SOCKET socket) {
        served = Connection::Accepted(socket);
        served->Start({.message = [&](Opcode, Bytes message) {
                           heard.set_value(std::string(AsText(message)));
                           served->Handled(message.size());
                           served->Send(Opcode::Text, AsBytes("back"));
                       },
            .sent = [](size_t) {}, .heard = [] {}, .closed = [&](std::string) { over.set_value(); }});
    }, problem);
    CHECK(listener != nullptr);
    auto client = Connection::Connect("127.0.0.1", listener->Port(), std::chrono::seconds(5), problem);
    CHECK(client != nullptr);
    client->Start({.message = [&](Opcode, Bytes message) { answered.set_value(std::string(AsText(message))); }, .sent = [](size_t) {}, .heard = [] {}, .closed = [](std::string) {}});
    CHECK(client->Send(Opcode::Text, AsBytes("there")) > 5);
    CHECK_EQUAL(heard.get_future().get(), "there");
    CHECK_EQUAL(answered.get_future().get(), "back");
    client->Close();
    CHECK(over.get_future().wait_for(std::chrono::seconds(5)) == std::future_status::ready);
    CHECK(!Connection::Connect("127.0.0.1", 1, std::chrono::seconds(5), problem));
    CHECK(!problem.empty());
}

TEST(FailuresAreSaidAsTheOtherAppsSayThem) {
    PartFailure failure = PartFailure::Make("host", std::nullopt, std::nullopt);
    failure.restarted = true;
    const std::string when = When(failure.at, Now());
    CHECK(when.starts_with("at "));
    CHECK_EQUAL(failure.Headline(), "The AgentTerm host stopped unexpectedly " + when + " and was started again.");
    CHECK_EQUAL(failure.Headline("Studio"), "The host on Studio stopped unexpectedly " + when + " and was started again.");
    CHECK_EQUAL(failure.Details(), std::string("No session was running in it."));
    failure.ended = {{"deploy", "/a"}, {"Shell", "/b"}};
    CHECK_EQUAL(failure.Details(), std::string("Its 2 sessions ended: deploy, Shell."));
    failure.broken = true;
    CHECK(failure.Headline().ends_with("so it is not started again by itself."));
    failure = PartFailure::Make("listener", "Local Network 192.168.1.3", std::nullopt);
    CHECK_EQUAL(failure.Headline(), "Other devices cannot reach the host: it could not listen on its Local Network address 192.168.1.3 " + when + ".");
}

TEST(PathsAreQuotedForAShell) {
    CHECK_EQUAL(QuotedPath("C:\\Users\\a\\b-1.txt"), std::string("C:\\Users\\a\\b-1.txt"));
    CHECK_EQUAL(QuotedPath("C:\\My Files\\it's.txt"), std::string("\"C:\\My Files\\it's.txt\""));
    CHECK_EQUAL(QuotedPath("C:\\\u1EA3nh.png"), std::string("\"C:\\\u1EA3nh.png\""));
    // PowerShell would run what is in these.
    CHECK_EQUAL(QuotedPath("C:\\$(calc).txt"), std::string("'C:\\$(calc).txt'"));
    CHECK_EQUAL(QuotedPath("C:\\a\u201D; calc '.txt"), std::string("'C:\\a\u201D; calc ''.txt'"));
}

TEST(TheTabOnShowStaysWhenTheirOrderChanges) {
    TabSplit split;
    const TabSplit::Members before = {"a", "b", "c"}, after = {"b", "a", "c"};
    CHECK_EQUAL(split.Tab(SplitPart::Main, before), std::string("a"));
    split.Keep(before);
    CHECK_EQUAL(split.Tab(SplitPart::Main, after), std::string("a"));
}

TEST(TheSpeakerSaysWhyThereIsNothingToRead) {
    const auto says = [](const std::string& agent, const std::optional<AgentState>& state, std::optional<bool> hooks, const char* words) {
        return WhyNothingToRead(agent, state, hooks ? std::optional(AgentLink{hooks}) : std::nullopt).find(words) != std::string::npos;
    };
    CHECK(says("", std::nullopt, std::nullopt, "no agent is at work"));
    CHECK(says("Codex", std::nullopt, std::nullopt, "Settings > Agent Hooks"));
    CHECK(says("Codex", std::nullopt, false, "Settings > Agent Hooks"));
    CHECK(says("Claude Code", std::nullopt, true, "not done yet"));
    AgentState working;
    working.kind = AgentState::Kind::Working;
    CHECK(says("Claude Code", working, true, "not done yet"));
    CHECK(says("Copilot CLI", AgentState::Done(std::nullopt), true, "did not tell"));
    CHECK(says("Claude Code", AgentState::Done("API Error", agent_stop::kLimit), true, "did not finish (stopped: limit reached)"));
}
