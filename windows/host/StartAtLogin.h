#pragma once
#include <optional>

namespace agentterm {

/// Whether Windows starts the host when the user signs in, so that a device finds its sessions
/// without anyone opening the app: a value of ours under the user's Run key.
class StartAtLogin {
public:
    /// Nothing for a host of a test, which has a state folder of its own.
    static std::optional<StartAtLogin> OfThisBuild();
    /// Also false when the user turned it off in Settings > Apps > Startup, or the program moved.
    bool IsOn() const;
    /// False when it could not be changed.
    bool Set(bool isOn) const;
};

}
