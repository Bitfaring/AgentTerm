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

#include "Accessibility.h"
#include "AnswerReader.h"
#include "Canvas.h"
#include "Grid.h"
#include "HostKeeper.h"
#include "CrashNote.h"
#include "HostModel.h"
#include "Notifications.h"
#include "PairedHosts.h"
#include "Preferences.h"
#include "QrCode.h"
#include "Rect.h"

namespace agentterm {

/// What the user is asked before something that cannot be undone.
struct Question {
    std::string title, text, action;
    std::function<void()> act;
    /// Return does not do what cannot be undone.
    bool isDestructive = true;
};

/// By name, over what is under it: a window redrawn often enough that it moves.
struct Motion {
    float from = 0, to = 0;
    ULONGLONG since = 0;
    /// The picture it was last in: one that was away does not come from where it was.
    uint64_t drawn = 0;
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
    /// The app was opened, and how it ended the last time, when that was a crash. Asks what may be
    /// reported, when nobody said yet.
    void ReportStart(const std::optional<CrashNote>& crash);
    /// Opens a pairing link the app was started with.
    void OpenLink(const std::string& link);
    HWND Handle() const { return window_; }

    /// The class of the window of this build's app on this port, by which a second start finds it.
    static std::wstring ClassName();
    static constexpr ULONG_PTR kLinkData = 0x41545031;

private:
    static LRESULT CALLBACK Receive(HWND window, UINT message, WPARAM first, LPARAM second);
    LRESULT Handle(UINT message, WPARAM first, LPARAM second);

    enum class Place { Sessions, Settings };
    enum class SettingsTab { General, Shell, Speech, Hooks, Permissions, Privacy };

    // Window.cpp
    void Post(std::function<void()> work) { mailbox_->Post(std::move(work)); }
    /// For what may end after the window.
    ToWindow Box() const { return [box = mailbox_](std::function<void()> work) { box->Post(std::move(work)); }; }
    void DoPosted();
    void Changed();
    void Paint();
    void SetScale(UINT dpi);
    void DropGrids();
    void KeepPlace();
    LRESULT HitTest(LPARAM where);
    /// Within a second, all changes at once.
    void SavePreferences() { isUnsaved_ = true; }
    void WritePreferences();
    /// `computer` is the number of the paired one it is of, empty for this PC; not known yet, it is
    /// filled in once it is paired with.
    HostModel::Events EventsOf(std::shared_ptr<std::string> computer);
    HostModel& Host() { return remote_ ? *remote_ : *local_; }
    void ShowComputer(const std::string& id);
    /// Takes away what Windows shows of the other computer.
    void ForgetToasts();
    void PairComputer(const std::string& link);
    void Fail(const std::string& words);

    void ShowPlace(Place place, bool isToggling);
    void ShowSettings(SettingsTab tab);
    /// Closing the window leaves the app in the notification area, when that is wanted.
    void CloseWindow();
    void Quit();
    void ShowAgain();
    void AddTrayIcon();
    void TrayMenu();
    /// Has Windows tell of an agent that is done or waits.
    void Alert(const std::string& computer, const HostModel::Told& told);
    /// What the user did with a notification.
    void Respond(const Notifications::Response& response);
    /// The model of a computer, while it is connected to.
    HostModel* ModelOf(const std::string& computer);
    /// Whose sessions are before the user's eyes.
    void UpdateLookedAt();
    void KeepSplits();
    void WatchNotices();

    // WindowDraw.cpp
    void Draw();
    void DrawTitleBar(Rect bar);

    // WindowMenus.cpp
    void DrawMenus(const Rect& bar, float room);
    float MenusWidth();
    /// The menus by the keyboard, or by their one sign in a narrow window.
    void OpenMenus();
    void OpenBarMenu(int index);
    std::vector<MenuItem> FileMenu();
    std::vector<MenuItem> TabMenu();
    std::vector<MenuItem> ViewMenu();
    void AddCloseItems(std::vector<MenuItem>& items, const std::string& keep);
    bool MenuKey(WPARAM key);
    void ChooseItem(size_t index);
    /// The keyboard to the next of what can be worked, or the one before.
    bool MoveFocus(int by);
    bool ActOnFocus();
    /// What a screen reader is told is in the window.
    std::vector<AccessibleItem> Parts();

    // WindowDraw.cpp
    void DrawPlaces(Rect strip);
    void DrawFolders(Rect side);
    void DrawFolderRow(const std::string& folder, Rect& at);
    void DrawSessionRow(const SessionInfo& session, Rect& at, bool isLoose);
    void DrawTabs(Rect strip);
    void DrawTab(const SessionInfo& session, const Rect& at, size_t place);
    void DrawSplitToggles(Rect at);
    /// Opens Windows' own voice typing, which types into the terminal.
    void Dictate();
    /// What the agent in front said at the end of its turn, or nothing.
    std::string AnswerInFront();
    void ToggleReading();
    void StateInFront(const std::optional<AgentState>& before, const std::optional<AgentState>& now);
    /// Another session is in front than the one whose answer is read.
    void StopReadingOfAnother();
    void DrawBanners(Rect& area);
    void DrawWelcome(const Rect& area);
    void DrawAway(const Rect& area);
    void DrawTip();
    void DrawStateMark(const SessionInfo& session, const Rect& at, float size, Color ground);
    /// The sign of the device whose size a session has, when it is not this window's.
    const wchar_t* SizedElsewhere(const SessionInfo& session);
    void SessionMenu(const SessionInfo& session, Point at, bool isTab);
    void FolderMenu(const std::string& path, Point at);
    void ComputerMenu(const Rect& below);
    void AskToEnd(const SessionInfo& session);
    void AskToForget(const std::string& id, const std::string& name);
    /// Ends those of the strip that are not pinned, but for one.
    void CloseTabs(const std::string& keep);
    std::vector<const SessionInfo*> ThoseToClose(const std::string& keep);
    void MoveTabBy(const std::string& id, int by);
    /// Calls what is given with the session, if it is still there.
    std::function<void()> With(const SessionInfo& session, std::function<void(const SessionInfo&)> act);
    /// Starts an agent or a shell, and goes to where it shows.
    void Start(const AgentInfo* agent) { ShowPlace(Place::Sessions, false), Host().Launch(agent); }
    std::string ComputerName() { return Host().IsLocal() ? "this PC" : Host().Name(); }

    // WindowTerminals.cpp
    /// A part of the window with a terminal in it.
    struct Pane {
        SplitPart part = SplitPart::Main;
        std::string session;
        Rect whole, terminal, scrollTrack;
        Point origin;
        Grid* grid = nullptr;
        bool isForeign = false;
    };
    void DrawPanes(Rect area);
    void DrawGutter(const Rect& at, bool isAcross);
    void DrawPane(SplitPart part, const std::string& id, Rect area);
    void DrawTerminal(OpenTerminal& open, Pane& pane, Rect area);
    Grid* GridFor(const Screen& screen, const Rect& area);
    void DrawFindBar(const Rect& area);
    /// A terminal that waits with drawing is waited for only so long.
    void LimitHold(OpenTerminal& open);
    void EndHolds();
    void DrawUsageBand(const SessionInfo& session, Rect band);
    void DrawMeter(const Rect& at, double part, double used);
    void UsageDetails(Rect& at, SessionId id);
    void LinkDetails(Rect& at, SessionId id);
    void DrawNotices(const Rect& area);
    void DrawNotice(const FloatingNotices::Shown& shown, Rect& at);
    float NoticeHeight(const FloatingNotices::Shown& shown, float width) { return HeightOf(width, [&](Rect& at) { DrawNotice(shown, at); }); }
    const Pane* PaneAt(Point at) const;
    const Pane* FrontPane() const;
    OpenTerminal* TerminalAt(const Pane* pane) { return pane ? Host().ShownIn(pane->session) : nullptr; }
    OpenTerminal* Front() { return TerminalAt(FrontPane()); }

    // WindowPanels.cpp
    enum class Panel { None, PairDevice, PairComputer, AddFolder, Install, Onboarding };
    void OpenPanel(Panel panel);
    void ClosePanel();
    void DrawPanel();
    void DrawMenu();
    void DrawPopover();
    void DrawQuestion();
    /// Something the user asked for went wrong: why, and OK.
    void DrawFailure();
    /// What stands in front of all else, with a shadow around it, and what a click beside it does.
    void DrawSheet(const Rect& box, const Rect& whole, bool hasShade, std::function<void()> beside);
    void PairDevicePanel(Rect& at);
    void CodePart(Rect& at, const std::string& link);
    void WaysPart(Rect& at);
    void DevicesPart(Rect& at);
    void PairComputerPanel(Rect& at);
    void AddFolderPanel(Rect& at);
    void InstallPanel(Rect& at);
    void PanelTitle(Rect& at);
    void PanelButtons(Rect row);
    /// A right click's menu that copies a text which cannot be marked.
    std::function<void(Point)> CopyMenu(const std::string& text);
    void CommandBox(Rect& at, const std::string& command);
    void AddFolder();
    void AddFolderAt(const std::string& path, bool isChosen = true);
    void CheckFirewall();
    /// What Windows allows may be changed in its settings while the page is open.
    void CheckPermissions();
    void AllowDevices();

    // WindowSetup.cpp
    /// Shows the onboarding, once a run, when an agent on this PC misses its hooks.
    void OfferOnboarding();
    void OnboardingPanel(Rect& at);
    void DrawOnboarding();
    void ReportingStep(Rect& at);
    void SetReporting(const ReportingChoices& choices);
    /// Counts it, when the user allows it.
    void Report(const ReportedEvent& event);
    void CountPairing();
    void ShowStep(int step);
    bool IsAtPermissions() const;
    void FinishOnboarding();

    // WindowSettings.cpp
    void DrawSettingsList(Rect side);
    void DrawSettings(const Rect& area);
    void GeneralSettings(Rect& at);
    void ShellSettingsPart(Rect& at);
    void TerminalSettings(Rect& at);
    void AgentSettings(Rect& at);
    /// The agents and what each has of the app's.
    void AgentList(Rect& at);
    void AgentCard(Rect& at, const AgentSetupState& state, bool isBusy);
    void SpeechSettings(Rect& at);
    void PermissionSettings(Rect& at);
    void PrivacySettings(Rect& at);
    void SettingsHeader(Rect& at, const wchar_t* sign, Color tint, const std::string& title, const std::string& text);
    void Card(Rect& at, const std::function<void(Rect&)>& draw);
    void SettingSwitch(Rect& at, const std::string& label, const std::string& detail, const std::string& help, bool isOn, std::function<void(bool)> act);
    void CheckBox(Rect& at, const std::string& label, bool isOn, std::function<void(bool)> act);
    void KeepLooks();

    // WindowWidgets.cpp. Widgets are drawn and told where they are at once.
    float Px(float size) const { return float(int(size * scale_ + 0.5f)); }
    TextStyle Style(float size) const { return {.size = size * scale_}; }
    enum class Look { Plain, Raised, Main, Destructive, Away };
    /// On the bar, in a card, in a panel, on the welcome.
    enum class Size { Bar, Small, Usual, Large };
    struct ButtonWords {
        std::string label;
        const wchar_t* icon = nullptr;
        std::optional<Color> iconColor;
        std::string tip;
        bool hasMenu = false;
        /// Its program is not there.
        bool isMissing = false;
        /// What a screen reader says, where the label alone does not say of what it is.
        std::string spoken;
    };
    float ButtonWidth(const ButtonWords& words, Size size = Size::Usual);
    float ButtonHeight(Size size) const;
    void Button(const Rect& at, const ButtonWords& words, Look look, std::function<void()> act, bool isEnabled = true, Size size = Size::Usual);
    /// Cut off the right of a row, in the middle of its height.
    void ButtonIn(Rect& row, const ButtonWords& words, Look look, std::function<void()> act, bool isEnabled = true, Size size = Size::Usual);
    void IconButton(const Rect& at, const wchar_t* icon, float size, const std::string& tip, std::function<void()> act, Color color = theme::kDim);
    void Sign(const wchar_t* sign, const Rect& at, float size, Color color, Color ground = theme::kPanel);
    void Switch(const Rect& at, bool isOn, std::function<void(bool)> act, const std::string& tip = {}, const std::string& name = {});
    void Label(Rect& at, const std::string& text, const TextStyle& style, Color color, float gap = 0);
    /// A sign and words beside it, on as many lines as they take.
    void SignLabel(Rect& at, const wchar_t* sign, const std::string& text, float size, Color signColor, Color color, float gap = 0);
    void Choice(const Rect& at, const std::string& label, std::function<std::vector<MenuItem>()> items, const std::string& name);
    void Line(Rect& at, float around = 0);
    /// What is waited for, by a name of its own. Out of sight for a moment, as most answers are
    /// there at once; a long wait is called one, and can be tried again when `retry` is given.
    /// `cover` goes behind it.
    void Loading(const std::string& name, const std::string& words, const Rect& area, std::optional<Color> cover, std::function<void()> retry = {});
    /// How high something drawn from the top down is at a width: it is drawn without being seen.
    float HeightOf(float width, const std::function<void(Rect&)>& draw);
    Rect Whole() const;
    /// Text drawn by hand, told to a screen reader as well.
    void Read(const std::string& text, const Rect& at) { AddControl({.role = Role::Text, .name = text, .area = at}); }
    /// A name cut in its middle to fit: its end often tells it from the others.
    std::string CutMiddle(const std::string& text, const TextStyle& style, float width);
    /// A path cut at its beginning to fit: its end says which it is.
    std::string CutStart(const std::string& text, const TextStyle& style, float width);
    /// Something is waited for: lines around, the brightest going on.
    void Spinner(Point middle, float size, Color color = Color::White(0.6f));
    /// Has the window drawn again so soon, for something that moves.
    void Move(UINT every);
    /// Where something that moves is now, on its way to `to`. The first time it is at `from`.
    float Eased(const std::string& name, float from, float to, float milliseconds);
    /// The thumb of a part that scrolls, while the pointer is over it.
    void ScrollBar(const Rect& room, float& scroll, float overflow);
    /// Draws what may be taller than its room, which then scrolls.
    void ScrollIn(const Rect& room, float used, float& scroll, float& overflow, const std::function<void()>& draw);

    struct Hit {
        Rect area;
        std::function<void()> act;
        std::function<void(Point)> menu;
        std::string tip;
        /// The tab or the folder that is dragged by it.
        std::string tab, folder;
        /// What it is to the keyboard and to a screen reader; nothing where it is only more room
        /// around something else.
        Role role = Role::None;
        std::string name;
        bool isOn = false;
        /// Done as it is pressed, as what opens a menu is; the rest once it is let go over it.
        bool isInstant = false;
        /// The thumb of a part that scrolls: what it moves, and how far.
        float* scroll = nullptr;
        float overflow = 0;
        /// All of it, also what is cut off at the edge of a part that scrolls.
        Rect whole{};
    };
    /// By a copy of it: what it does may draw anew, which drops the one it was called by.
    static void Act(std::function<void()> act) { act(); }
    void AddHit(Hit hit);
    bool IsOver(const Rect& area) const;
    /// Asked while drawing: the picture is made anew when the answer is another.
    bool IsPointerIn(Rect area) const;
    /// Held down on it, and not yet let go.
    bool IsPressed(const Rect& area) const { return held_ && held_->whole == area && IsOver(area); }
    void LetGo(Point at);
    const Hit* HitAt(Point at) const;
    void OpenMenu(const Rect& below, std::vector<MenuItem> items, float width = 0);
    void OpenPopover(const Rect& above, float width, std::function<void(Rect&)> draw);

    /// A text field of Windows' own, in which every input method works as anywhere else.
    enum class Field { Link, Startup, Find, Program };
    static bool IsLong(Field field) { return field == Field::Startup; }
    void PlaceField(Field field, const Rect& at);
    void HideFields();
    void CutOut(Field field, HWND handle);
    HWND FieldWindow(Field field) const;
    std::string FieldText(Field field) const;
    void SetFieldText(Field field, const std::string& text);
    void DropField(Field field);
    static const char* NameOf(Field field);
    /// Something in the window that the keyboard can go to, or that is read out. Unlike a `Hit`
    /// also when it is out of sight in a part that scrolls.
    struct Control {
        std::string key;
        Role role = Role::None;
        std::string name, help, value;
        bool isOn = false;
        Rect area;
        std::function<void()> act;
        std::optional<Field> field;
        std::optional<Rect> clip;
        float* scroll = nullptr;
    };
    void AddControl(Control control);
    static LRESULT CALLBACK FieldReceive(HWND field, UINT message, WPARAM first, LPARAM second, UINT_PTR id, DWORD_PTR self);

    // WindowInput.cpp
    bool KeyDown(WPARAM key, LPARAM about);
    bool Shortcut(WPARAM key, bool isControl, bool isShift, bool isAlt);
    void KeyUp(WPARAM key);
    /// What was typed, pasted or dropped in a terminal, which is brought back to its last lines.
    void SendTyped(OpenTerminal& open, const Bytes& typed);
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
    /// Where what is dragged would go.
    void AimDrag(Point at);
    void Drop();
    static TerminalPoint InTerminal(const Pane& pane, Point at);
    bool HasModal() const { return menu_ || popover_ || question_ || !failure_.empty() || panel_ != Panel::None; }
    void Copy();
    void Paste();
    void PastePicture(OpenTerminal& open);
    void TypePaths(OpenTerminal& open, const std::vector<std::string>& paths);
    /// The hand over what Ctrl+Click opens.
    void LookForLink();
    void TellFocus();
    void PutInClipboard(const std::string& text);
    void OpenFind();
    void CloseFind();
    void Zoom(int by);
    void SetFullScreen(bool isFull);
    void TerminalMenu(Point at);
    void DropFiles(HDROP drop);
    void RestartBlink();
    /// Starts or stops the blinking, as the cursor last drawn asks.
    void KeepBlinking();
    void Blink();

    HWND window_ = nullptr;
    HostKeeper& keeper_;
    Preferences looks_;
    Reports reports_;
    bool isUnsaved_ = false;
    PairedHosts paired_;
    std::unique_ptr<HostModel> local_, remote_;

    /// What other threads have for the window's. Shared with them: some end after the window.
    struct Mailbox {
        std::mutex mutex;
        std::deque<std::function<void()>> posted;
        bool isWakeSent = false;
        /// None once the window has gone: nothing is taken any more.
        HWND window = nullptr;
        void Post(std::function<void()> work);
    };
    const std::shared_ptr<Mailbox> mailbox_ = std::make_shared<Mailbox>();
    ULONGLONG paintedAt_ = 0;
    bool isDirty_ = true;

    std::unique_ptr<Canvas> canvas_;
    /// The code on show, made once for each link.
    std::pair<std::string, std::optional<deskhub::QrCode>> qr_;
    std::unique_ptr<Grid> grid_;
    /// For terminals another device made larger than their part of the window, by their letters.
    std::map<float, std::unique_ptr<Grid>> smallGrids_;
    float scale_ = 1;
    std::vector<Hit> hits_;
    std::optional<Rect> hitClip_;
    /// How far the part that is being drawn is scrolled.
    float* hitScroll_ = nullptr;
    std::vector<Control> controls_;
    /// The control the keyboard is at, by its key; nothing until Tab is used.
    std::string focused_;
    std::unique_ptr<Accessibility> accessible_;
    std::vector<Rect> menuPlaces_;
    Rect titleBar_, maximizeButton_, sideEdge_, acrossEdge_, downEdge_, splitArea_, stripArea_, listArea_, settingsArea_;
    std::vector<Pane> panes_;
    std::function<void()> defaultAct_;

    Place place_ = Place::Sessions;
    SettingsTab settingsTab_ = SettingsTab::General;
    bool isTrayShown_ = false, isLeaving_ = false;
    UINT trayMade_ = 0;
    /// Whose notification Windows showed last: clicked, it is opened.
    /// None in a test's app, which leaves nothing where the user looks.
    std::unique_ptr<Notifications> notifications_;
    std::unique_ptr<AnswerReader> reader_;
    /// The session whose answer is read.
    std::string readOf_;
    /// Of whom the last balloon was, where Windows has no notifications for the app.
    Notifications::Toast alerted_;
    std::map<std::pair<std::string, uint64_t>, std::pair<SessionId, AgentState>> asked_;
    bool isActive_ = false;

    Point pointer_{-1, -1};
    /// What of the picture asked whether the pointer is over it, and was told.
    mutable std::vector<std::pair<Rect, bool>> askedOver_;
    bool isTracking_ = false;
    std::string tip_;
    Point tipAt_;
    bool isTipShown_ = false;
    std::optional<std::string> link_;

    enum class Drag { None, Select, Mouse, Scroll, Tab, Folder, SideEdge, Across, Down, Bar };
    Drag drag_ = Drag::None;
    GhosttyMouseButton dragButton_ = GHOSTTY_MOUSE_BUTTON_UNKNOWN;
    std::string dragged_;
    /// What the button of the pointer went down on, and where.
    std::optional<Hit> held_;
    Point heldFrom_;
    struct Target {
        /// Over a part of the split; or else before one of the strip or the list, or after all.
        std::optional<SplitPart> part;
        std::optional<std::string> before;
        /// Where the mark is that shows it.
        Rect mark;
    };
    std::optional<Target> target_;
    std::vector<std::pair<std::string, Rect>> tabPlaces_, rowPlaces_, folderPlaces_;
    Point dragFrom_;
    bool isDragMoved_ = false;
    float scrollGrab_ = 0;
    int wheelRest_ = 0;
    double wheelPixels_ = 0;
    /// The keys that went to a program, by which session's it was: they come up there too.
    std::map<WPARAM, std::pair<std::string, KeyPress>> pressed_;

    static constexpr UINT_PTR kBlinkTimer = 1, kHoldTimer = 6, kSizeTimer = 7, kMotionTimer = 8;
    /// How many times the cursor goes on or off before it stays.
    static constexpr int kBlinks = 500;
    bool hasFocus_ = false, isLit_ = true, isBlinking_ = false;
    int blinksLeft_ = kBlinks;
    /// The terminals whose programs asked to wait with drawing: how many times, and since when.
    std::map<std::string, std::pair<int, ULONGLONG>> holds_;
    static constexpr UINT kLongestHold = 500;
    /// How long a size has to stay before a host is told.
    static constexpr UINT kSizeStays = 120;
    bool isHoldTimed_ = false, isSizeTimed_ = false;
    /// What is waited for on screen: since when, and when it was last drawn.
    std::map<std::string, std::pair<ULONGLONG, ULONGLONG>> waits_;
    std::map<std::string, Motion> motions_;
    uint64_t pictures_ = 0;
    /// How soon what is on screen moves on; nothing while it stands still.
    std::optional<UINT> movesIn_;
    std::wstring composing_;
    wchar_t highSurrogate_ = 0;

    Panel panel_ = Panel::None;
    float panelScroll_ = 0, panelOverflow_ = 0;
    std::optional<Question> question_;
    struct Menu {
        Rect below;
        float width = 0;
        std::vector<MenuItem> items;
        float scroll = 0, overflow = 0;
        /// Which of the app's menus it is, and the item the keyboard is at.
        int bar = -1, chosen = -1;
        bool isFollowing = false;
    };
    std::optional<Menu> menu_;
    struct Popover {
        Rect above;
        float width = 0;
        std::function<void(Rect&)> draw;
        float scroll = 0, overflow = 0;
    };
    std::optional<Popover> popover_;
    float foldersScroll_ = 0, foldersOverflow_ = 0, tabsScroll_ = 0, tabsOverflow_ = 0, settingsScroll_ = 0, settingsOverflow_ = 0, noticesScroll_ = 0, noticesOverflow_ = 0;
    /// The tab in front as last drawn: another one is brought into sight.
    std::string tabInSight_;
    /// The notices shown in full, by number: how far each is scrolled, and by how much it can be.
    struct OpenNotice {
        float scroll = 0, overflow = 0;
        Rect area;
    };
    std::map<uint64_t, OpenNotice> openNotices_;
    Rect noticesArea_;
    /// Where the card of each notice is, by its number.
    std::vector<std::pair<uint64_t, Rect>> noticePlaces_;
    /// The cards as last drawn, and those that go: since when.
    std::vector<std::pair<FloatingNotices::Shown, float>> drawnNotices_;
    struct GoingNotice {
        FloatingNotices::Shown shown;
        float y = 0;
        ULONGLONG since = 0;
    };
    std::vector<GoingNotice> goingNotices_;
    std::map<Field, HWND> fields_;
    std::vector<Field> placed_;
    /// What stands over the rest, where the fields, which Windows draws itself, are to leave room.
    std::vector<Rect> covers_;
    Rect findBar_;
    std::map<Field, std::vector<RECT>> cutOut_;
    HFONT fieldFont_ = nullptr, codeFont_ = nullptr;
    HBRUSH fieldBrush_ = nullptr;

    int step_ = 0;
    /// The onboarding has the step that asks what may be reported, and what its switches say.
    bool asksReporting_ = false;
    ReportingChoices offered_;
    /// This opening of the pairing panel was counted.
    bool isPairingCounted_ = false;
    bool hidesOnboarding_ = false, isOnboardingOffered_ = false;
    /// Seconds the pairing panel is open.
    int pairingSeconds_ = 0;

    std::string failure_;
    std::optional<bool> isAllowed_;
    /// Whether Windows shows this app's notifications, when it says.
    std::optional<bool> canNotify_;
    /// Another look at the firewall is under way.
    bool isCheckingFirewall_ = false;
    bool isAllowing_ = false;
    std::string allowProblem_;
    std::vector<std::string> knownDevices_;
    std::string justPaired_;
    /// The text copied last, whose button says so for a moment.
    std::string copied_;
    ULONGLONG copiedAt_ = 0;
    bool WasCopied(const std::string& text) const { return copied_ == text && GetTickCount64() - copiedAt_ < 2000; }
    void CopyFrom(const std::string& text);
    /// The agent whose install is told of, and whether it was looked for again.
    std::string installing_;
    bool hasLookedAgain_ = false;
    /// The commands of the host's settings as last put in their field.
    std::optional<std::string> startupShown_;
    bool isOtherProgram_ = false;
    std::unique_ptr<HostModel> pairing_;
    std::string pairProblem_;
    bool isFinding_ = false;
    std::string findIn_;

    bool isFullScreen_ = false;
    WINDOWPLACEMENT beforeFull_{sizeof(WINDOWPLACEMENT)};
};

}
