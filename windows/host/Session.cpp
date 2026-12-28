#include "Session.h"

namespace agentterm {

namespace {
constexpr size_t kMostBehind = 4 * 1024 * 1024;
constexpr auto kPackingDelay = std::chrono::seconds(3);

int64_t RandomStart() {
    const Bytes random = RandomBytes(5);
    int64_t start = 0;
    for (const uint8_t byte : random) start = start << 8 | byte;
    return start;
}
}

Session::Session(SessionInfo made, int screenLines, size_t recentOutput)
    : info(std::move(made)), arbiter(info.size), recent(recentOutput), written(RandomStart()), mirror_(info.size, screenLines), mirrorLoop_("screen") {}

Session::~Session() {
    mirrorLoop_.Stop();
    pty.reset();
}

void Session::Arrived(size_t count) {
    if ((backlog_ += count) > kMostBehind) {
        pty->PauseReading(true);
        // The mirror may have caught up between the two, and would not say so again.
        if (backlog_ <= kMostBehind / 2) pty->PauseReading(false);
    }
}

void Session::Mirror(Bytes output) {
    mirrorLoop_.Post([this, output = std::move(output)] {
        mirror_.Feed(output);
        if (std::string title = mirror_.Title(); title != title_) {
            title_ = std::move(title);
            if (titled) titled(title_);
        }
        PackLater();
        const size_t count = output.size(), before = backlog_.fetch_sub(count);
        if (before > kMostBehind / 2 && before - count <= kMostBehind / 2) pty->PauseReading(false);
    });
}

void Session::WithMirror(std::function<void(ScreenMirror&)> work) {
    mirrorLoop_.Post([this, work = std::move(work)] {
        work(mirror_);
        PackLater();
    });
}

void Session::PackLater() {
    if (isPackingAsked_) return;
    isPackingAsked_ = true;
    mirrorLoop_.After(kPackingDelay, [this] {
        isPackingAsked_ = false;
        mirror_.Compress();
    });
}

}
