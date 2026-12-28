#pragma once
#include <windows.h>

#include <functional>
#include <map>
#include <memory>
#include <string>
#include <vector>

#include "Rect.h"

namespace agentterm {

/// What a part of the window is to one who cannot see it.
enum class Role { None, Text, Button, Switch, Choice, Link, Tab, Item, Terminal };

/// One part as UI Automation has it, by which Narrator and other screen readers read the window and
/// work it.
struct AccessibleItem {
    /// The same for as long as it is the same part.
    std::string key;
    std::string name, help, value;
    Role role = Role::Text;
    /// A switch that is on, or the tab or the row in front.
    bool isOn = false;
    bool isOutOfSight = false, isFocused = false;
    /// In the window's own pixels.
    Rect area;
    std::function<void()> act;
};

/// The window's side of UI Automation: a list of its parts, read anew when it was drawn anew and
/// someone asks. The window draws itself, so Windows knows of none of them.
class Accessibility {
public:
    /// `read` gives the parts now; `run` does something on the window's thread, later.
    Accessibility(HWND window, std::function<std::vector<AccessibleItem>()> read, std::function<void(std::function<void()>)> run);
    ~Accessibility();
    Accessibility(const Accessibility&) = delete;
    Accessibility& operator=(const Accessibility&) = delete;

    /// What `WM_GETOBJECT` is answered.
    LRESULT Answer(WPARAM first, LPARAM second);
    /// The window was drawn anew.
    void Drawn();
    /// The keyboard went to a part.
    void Focused(const std::string& key);
    /// Read out at once, whatever the reader is at.
    void Say(const std::string& words);
    /// What Windows' own text field in the window is for.
    static void Name(HWND field, const std::string& name);

    struct Tree;

private:
    std::shared_ptr<Tree> tree_;
};

}
