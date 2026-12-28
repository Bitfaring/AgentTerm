#include "FolderWatch.h"

#include "Log.h"

namespace agentterm {

FolderWatch::FolderWatch(const std::filesystem::path& folder, std::function<void()> changed) : stop_(CreateEventW(nullptr, TRUE, FALSE, nullptr)) {
    std::error_code ignored;
    std::filesystem::create_directories(folder, ignored);
    // Asked for here, so that nothing written after this is missed.
    const HANDLE change = FindFirstChangeNotificationW(folder.c_str(), FALSE, FILE_NOTIFY_CHANGE_FILE_NAME | FILE_NOTIFY_CHANGE_LAST_WRITE);
    if (change == INVALID_HANDLE_VALUE) {
        Log("what the agents' hooks say cannot be watched for (error " + std::to_string(GetLastError()) + ")");
        return;
    }
    thread_ = std::thread([change, stop = stop_.Get(), changed = std::move(changed)] {
        const HANDLE events[] = {stop, change};
        while (WaitForMultipleObjects(2, events, FALSE, INFINITE) == WAIT_OBJECT_0 + 1) {
            // Asked for again before looking: what comes while looking is told of too.
            const BOOL goesOn = FindNextChangeNotification(change);
            changed();
            if (!goesOn) break;
        }
        FindCloseChangeNotification(change);
    });
}

FolderWatch::~FolderWatch() {
    SetEvent(stop_.Get());
    if (thread_.joinable()) thread_.join();
}

}
