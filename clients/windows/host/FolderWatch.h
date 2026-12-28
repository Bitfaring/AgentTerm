#pragma once
#include <filesystem>
#include <functional>
#include <thread>

#include "Programs.h"

namespace agentterm {

/// Tells when a file in a folder was written or put there, on a thread of its own.
class FolderWatch {
public:
    /// Makes the folder when there is none.
    FolderWatch(const std::filesystem::path& folder, std::function<void()> changed);
    ~FolderWatch();
    FolderWatch(const FolderWatch&) = delete;
    FolderWatch& operator=(const FolderWatch&) = delete;

private:
    OwnedHandle stop_;
    std::thread thread_;
};

}
