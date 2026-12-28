#pragma once
#include <windows.h>
#include <shellapi.h>

#include <deque>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <vector>

#include "Canvas.h"
#include "Grid.h"
#include "HostKeeper.h"
#include "HostModel.h"
#include "PairedHosts.h"
#include "Preferences.h"
#include "Rect.h"

namespace agentterm {

/// What the user is asked before something that cannot be undone.
struct Question {
    std::string title, text, action;
    std::function<void()> act;
};

struct MenuItem {
    std::string label;
    std::function<void()> act;
    const wchar_t* icon = nullptr;
    /// What does the same on the keyboard.
    std::string keys;
    bool isSeparator = false;
    bool isEnabled = true;
    static MenuItem Separator() {
        MenuItem item;
        item.isSeparator = true;
        return item;
    }
};

/// The app's window. It draws all it shows itself, anew whenever something changed, and keeps where
/// what can be clicked was drawn.
class Window {
public:
    Window(HINSTANCE instance, HostKeeper& keeper);
    ~Window();
    Window(const Window&) = delete;
    Window& operator=(const Window&) = delete;

    void Show(int how);
    /// Opens a pairing link the app was started with.
    void OpenLink(const std::string& link);
    HWND Handle() const { return window_; }

    /// The class of the window of this build's app on this port, by which a second start finds it.
    static std::wstring ClassName();
    static constexpr ULONG_PTR kLinkData = 0x41545031;

private:
    static LRESULT CALLBACK Receive(HWND window, UINT message, WPARAM first, LPARAM second);
    LRESULT Handle(UINT message, WPARAM first, LPARAM second);

    // Window.cpp
    void Post(std::function<void()> work);
    void DoPosted();
    void Changed();
    void Paint();
    void SetScale(UINT dpi);
    void DropGrids();
    void KeepPlace();
    LRESULT HitTest(LPARAM where);
    void SavePreferences();
    HostModel::Events EventsOf(bool isRemote);
    HostModel& Host() { return remote_ ? *remote_ : *local_; }
    void ShowComputer(const std::string& id);
    void PairComputer(const std::string& link);
    void Fail(const std::string& words);

    // WindowDraw.cpp
    void Draw();
    void DrawTitleBar(Rect bar);
    void DrawStrip(Rect strip);
    void DrawFolders(Rect side);
    void DrawTabs(Rect strip);
    void DrawBanners(Rect& area);
    void DrawTerminal(Rect area);
    Grid* GridFor(const Screen& screen, const Rect& area);
    void DrawFindBar(const Rect& area);
    void DrawWelcome(const Rect& area);
    void DrawAway(const Rect& area);
    void DrawStatus(Rect bar);
    void DrawTip();
    void SessionMenu(const SessionInfo& session, Point at);
    void FolderMenu(const std::string& path, Point at);
    void ComputerMenu(const Rect& below);
    void AskToEnd(const SessionInfo& session);

    // WindowPanels.cpp
    enum class Panel { None, PairDevice, Settings, PairComputer, AddFolder };
    void OpenPanel(Panel panel);
    void ClosePanel();
    void DrawPanel();
    /// Ends what scrolls of a panel: where its buttons go.
    Rect PanelFooter();
    void DoneFooter();
    void DrawMenu();
    void DrawQuestion();
    void PairDevicePanel(Rect& at);
    void WaysPart(Rect& at);
    void DevicesPart(Rect& at);
    void SettingsPanel(Rect& at);
    void PairComputerPanel(Rect& at);
    void AddFolderPanel(Rect& at);
    void AddFolder();
    void CheckFirewall();
    void AllowDevices();
    void KeepStartup();

    // Widgets, all of them drawn and told where they are at once.
    float Px(float size) const { return float(int(size * scale_ + 0.5f)); }
    TextStyle Style(float size) const { return {.size = size * scale_}; }
    TextStyle IconStyle(float size) const { return TextStyle::Icon(size * scale_); }
    enum class Look { Plain, Raised, Main, Destructive, Away };
    struct ButtonWords {
        std::string label;
        const wchar_t* icon = nullptr;
        std::optional<Color> iconColor;
        std::string tip;
        bool hasMenu = false;
    };
    float ButtonWidth(const ButtonWords& words);
    void Button(const Rect& at, const ButtonWords& words, Look look, std::function<void()> act, bool isEnabled = true);
    void IconButton(const Rect& at, const wchar_t* icon, float size, const std::string& tip, std::function<void()> act, bool isChosen = false);
    void Switch(const Rect& row, bool isOn, std::function<void(bool)> act);
    void Label(Rect& at, const std::string& text, const TextStyle& style, Color color, float gap = 0);
    Rect SettingRow(Rect& at, const std::string& label, const std::string& note = {});
    void Choice(const Rect& at, const std::string& label, std::function<std::vector<MenuItem>()> items);

    struct Hit {
        Rect area;
        std::function<void()> act;
        std::function<void(Point)> menu;
        std::string tip;
        /// The tab that is dragged by it.
        std::string tab;
        bool isHand = false;
    };
    /// By a copy of it: what it does may draw anew, which drops the one it was called by.
    static void Act(std::function<void()> act) { act(); }
    void AddHit(Hit hit);
    bool IsOver(const Rect& area) const;
    const Hit* HitAt(Point at) const;
    void OpenMenu(const Rect& below, std::vector<MenuItem> items, float width = 0);

    /// A text field of Windows' own, in which every input method works as anywhere else.
    enum class Field { Link, Startup, Find };
    void PlaceField(Field field, const Rect& at, bool isMultiline = false);
    void HideFields();
    HWND FieldWindow(Field field) const;
    std::string FieldText(Field field) const;
    void SetFieldText(Field field, const std::string& text);
    void DropField(Field field);
    static LRESULT CALLBACK FieldReceive(HWND field, UINT message, WPARAM first, LPARAM second, UINT_PTR id, DWORD_PTR self);

    // WindowInput.cpp
    bool KeyDown(WPARAM key, LPARAM about);
    bool Shortcut(WPARAM key, bool isControl, bool isShift, bool isAlt);
    void Character(wchar_t unit);
    void TypeText(const std::string& text);
    void Composing(LPARAM what);
    void PlaceInputMethod();
    void MouseDown(Point at, GhosttyMouseButton button, WPARAM keys);
    void MouseMove(Point at, WPARAM keys);
    void MouseUp(Point at, GhosttyMouseButton button);
    void Wheel(Point at, int delta, WPARAM keys);
    void FocusChanged(bool hasFocus);
    void SetCursorShape();
    void KeepSelecting();
    void DragTab(Point at);
    TerminalPoint InTerminal(Point at) const;
    bool IsInTerminal(Point at) const { return isTerminalShown_ && terminalArea_.Contains(at); }
    bool HasModal() const { return menu_ || question_ || panel_ != Panel::None; }
    void Copy();
    void Paste();
    void PutInClipboard(const std::string& text);
    void OpenFind();
    void CloseFind();
    void Zoom(int by);
    void SetFullScreen(bool isFull);
    void TerminalMenu(Point at);
    void DropFiles(HDROP drop);
    void RestartBlink();

    HWND window_ = nullptr;
    HostKeeper& keeper_;
    Preferences looks_;
    PairedHosts paired_;
    std::unique_ptr<HostModel> local_, remote_;

    std::mutex mutex_;
    std::deque<std::function<void()>> posted_;
    bool isWakeSent_ = false;
    ULONGLONG paintedAt_ = 0;
    bool isDirty_ = true;

    std::unique_ptr<Canvas> canvas_;
    std::unique_ptr<Grid> grid_;
    /// For a terminal another device made larger than this window.
    std::unique_ptr<Grid> smallGrid_;
    float smallSize_ = 0;
    /// The one the terminal in view was drawn with: one of the two.
    Grid* shownGrid_ = nullptr;
    float scale_ = 1;
    std::vector<Hit> hits_;
    std::optional<Rect> hitClip_;
    Rect titleBar_, maximizeButton_, terminalArea_, scrollTrack_, sideEdge_;
    Point gridOrigin_;
    bool isTerminalShown_ = false;
    std::function<void()> defaultAct_;

    Point pointer_{-1, -1};
    bool isTracking_ = false;
    std::string tip_;
    Point tipAt_;
    bool isTipShown_ = false;
    std::optional<std::string> link_;

    enum class Drag { None, Select, Mouse, Scroll, Tab, SideEdge };
    Drag drag_ = Drag::None;
    GhosttyMouseButton dragButton_ = GHOSTTY_MOUSE_BUTTON_UNKNOWN;
    std::string draggedTab_;
    std::vector<std::pair<std::string, Rect>> tabPlaces_;
    Point dragFrom_;
    bool isDragMoved_ = false;
    float scrollGrab_ = 0;
    int wheelRest_ = 0;

    bool hasFocus_ = false, isLit_ = true;
    std::wstring composing_;
    wchar_t highSurrogate_ = 0;

    Panel panel_ = Panel::None;
    float panelScroll_ = 0, panelHeight_ = 0, panelOverflow_ = 0;
    Rect panelFooter_;
    std::optional<Question> question_;
    struct Menu {
        Rect below;
        float width = 0;
        std::vector<MenuItem> items;
        float scroll = 0, overflow = 0;
    };
    std::optional<Menu> menu_;
    float foldersScroll_ = 0, foldersOverflow_ = 0;
    std::map<Field, HWND> fields_;
    std::vector<Field> placed_;
    HFONT fieldFont_ = nullptr;
    HBRUSH fieldBrush_ = nullptr;

    std::string failure_;
    std::optional<bool> isAllowed_;
    bool isAllowing_ = false;
    std::string allowProblem_;
    std::vector<std::string> knownDevices_;
    std::string justPaired_;
    bool isCopied_ = false;
    std::unique_ptr<HostModel> pairing_;
    std::string pairProblem_;
    bool isFinding_ = false;

    bool isFullScreen_ = false;
    WINDOWPLACEMENT beforeFull_{sizeof(WINDOWPLACEMENT)};
};

}
