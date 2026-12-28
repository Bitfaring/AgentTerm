#pragma once
#include <windows.h>

#include "Programs.h"

namespace agentterm {

/// Starts the host again when it was killed or crashed with no window open to do so, as launchd does
/// on the Mac: another process of the same program, which waits for this one to end. It goes when the
/// host ends as asked, and once it has started the next, which has one of its own.
class Watcher {
public:
    static constexpr const wchar_t* kWatch = L"--watch";
    /// A host started by one: only to take the place of a host that died.
    static constexpr const wchar_t* kAgain = L"--again";

    /// For this process, unless it has one.
    void Start();
    void Stop();

    /// What the other process does.
    static int Watch(DWORD host);

private:
    OwnedHandle process_;
};

}
