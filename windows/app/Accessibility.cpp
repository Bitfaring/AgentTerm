#include "Accessibility.h"

#include <initguid.h>
#include <oleacc.h>
#include <uiautomation.h>
#include <wrl/client.h>
#include <wrl/implements.h>

#include <algorithm>
#include <set>

#include "Channel.h"
#include "Text.h"

namespace agentterm {

using Microsoft::WRL::ClassicCom;
using Microsoft::WRL::ComPtr;
using Microsoft::WRL::RuntimeClass;
using Microsoft::WRL::RuntimeClassFlags;

/// Kept by each part a reader still holds, also after the window has gone.
struct Accessibility::Tree {
    HWND window = nullptr;
    std::function<std::vector<AccessibleItem>()> read;
    std::function<void(std::function<void()>)> run;
    std::vector<AccessibleItem> items;
    bool isStale = true;
    std::map<std::string, int> numbers;
    int lastNumber = 0;
    /// The parts a reader was last told of.
    std::set<std::string> told;

    const std::vector<AccessibleItem>& Items() {
        if (window && std::exchange(isStale, false)) {
            items = read();
            // The numbers of those that are gone go too; none is given again.
            std::set<std::string> there;
            for (const AccessibleItem& one : items) there.insert(one.key);
            std::erase_if(numbers, [&](const auto& one) { return !there.contains(one.first); });
        }
        return items;
    }
    const AccessibleItem* Find(const std::string& key) {
        const auto& all = Items();
        const auto found = std::find_if(all.begin(), all.end(), [&](const AccessibleItem& one) { return one.key == key; });
        return found == all.end() ? nullptr : &*found;
    }
    int NumberOf(const std::string& key) {
        const auto [place, isNew] = numbers.try_emplace(key, lastNumber + 1);
        lastNumber += isNew ? 1 : 0;
        return place->second;
    }
};

namespace {

using Tree = Accessibility::Tree;
constexpr auto kOptions = ProviderOptions(ProviderOptions_ServerSideProvider | ProviderOptions_UseComThreading);

VARIANT Said(const std::string& text) {
    VARIANT value{};
    value.vt = VT_BSTR;
    value.bstrVal = SysAllocString(ToWide(text).c_str());
    return value;
}
VARIANT Said(bool is) {
    VARIANT value{};
    value.vt = VT_BOOL;
    value.boolVal = is ? VARIANT_TRUE : VARIANT_FALSE;
    return value;
}
VARIANT Said(long number) {
    VARIANT value{};
    value.vt = VT_I4;
    value.lVal = number;
    return value;
}

long KindOf(Role role) {
    switch (role) {
    case Role::Button: return UIA_ButtonControlTypeId;
    case Role::Switch: return UIA_CheckBoxControlTypeId;
    case Role::Choice: return UIA_ComboBoxControlTypeId;
    case Role::Link: return UIA_HyperlinkControlTypeId;
    case Role::Tab: return UIA_TabItemControlTypeId;
    case Role::Item: return UIA_ListItemControlTypeId;
    case Role::Terminal: return UIA_DocumentControlTypeId;
    case Role::Text: case Role::None: break;
    }
    return UIA_TextControlTypeId;
}

UiaRect OnScreen(HWND window, const Rect& area) {
    POINT corner{LONG(area.x), LONG(area.y)};
    ClientToScreen(window, &corner);
    return {double(corner.x), double(corner.y), double(area.w), double(area.h)};
}

class Root;
ComPtr<IRawElementProviderFragment> MakePart(const std::shared_ptr<Tree>& tree, const std::string& key);
ComPtr<IRawElementProviderFragmentRoot> MakeRoot(const std::shared_ptr<Tree>& tree);

class Part : public RuntimeClass<RuntimeClassFlags<ClassicCom>, IRawElementProviderSimple, IRawElementProviderFragment, IInvokeProvider, IToggleProvider, ISelectionItemProvider, IValueProvider> {
public:
    Part(std::shared_ptr<Tree> tree, std::string key) : tree_(std::move(tree)), key_(std::move(key)) {}

    // IRawElementProviderSimple
    IFACEMETHODIMP get_ProviderOptions(ProviderOptions* options) override { return *options = kOptions, S_OK; }
    IFACEMETHODIMP GetPatternProvider(PATTERNID pattern, IUnknown** provider) override {
        *provider = nullptr;
        const AccessibleItem* item = Item();
        if (!item) return UIA_E_ELEMENTNOTAVAILABLE;
        const bool isChosenOf = item->role == Role::Tab || item->role == Role::Item;
        if (pattern == UIA_InvokePatternId && item->act && item->role != Role::Switch) *provider = static_cast<IInvokeProvider*>(this);
        else if (pattern == UIA_TogglePatternId && item->role == Role::Switch) *provider = static_cast<IToggleProvider*>(this);
        else if (pattern == UIA_SelectionItemPatternId && isChosenOf) *provider = static_cast<ISelectionItemProvider*>(this);
        else if (pattern == UIA_ValuePatternId && (item->role == Role::Terminal || item->role == Role::Choice)) *provider = static_cast<IValueProvider*>(this);
        if (*provider) AddRef();
        return S_OK;
    }
    IFACEMETHODIMP GetPropertyValue(PROPERTYID property, VARIANT* told) override {
        VariantInit(told);
        const AccessibleItem* item = Item();
        if (!item) return UIA_E_ELEMENTNOTAVAILABLE;
        const bool isWorked = item->act != nullptr || item->role == Role::Terminal;
        switch (property) {
        case UIA_ControlTypePropertyId: *told = Said(KindOf(item->role)); break;
        case UIA_NamePropertyId: *told = Said(item->name); break;
        case UIA_HelpTextPropertyId: if (!item->help.empty() && item->help != item->name) *told = Said(item->help); break;
        case UIA_AutomationIdPropertyId: *told = Said(std::to_string(tree_->NumberOf(key_))); break;
        case UIA_IsEnabledPropertyId: *told = Said(isWorked || item->role == Role::Text); break;
        case UIA_IsKeyboardFocusablePropertyId: *told = Said(isWorked); break;
        case UIA_HasKeyboardFocusPropertyId: *told = Said(item->isFocused); break;
        case UIA_IsOffscreenPropertyId: *told = Said(item->isOutOfSight); break;
        case UIA_IsControlElementPropertyId: case UIA_IsContentElementPropertyId: *told = Said(true); break;
        default: break;
        }
        return S_OK;
    }
    IFACEMETHODIMP get_HostRawElementProvider(IRawElementProviderSimple** provider) override { return *provider = nullptr, S_OK; }

    // IRawElementProviderFragment
    IFACEMETHODIMP Navigate(NavigateDirection direction, IRawElementProviderFragment** to) override {
        *to = nullptr;
        if (direction == NavigateDirection_Parent) return MakeRoot(tree_).CopyTo(to);
        if (direction != NavigateDirection_NextSibling && direction != NavigateDirection_PreviousSibling) return S_OK;
        const auto& all = tree_->Items();
        const auto own = std::find_if(all.begin(), all.end(), [&](const AccessibleItem& one) { return one.key == key_; });
        if (own == all.end()) return UIA_E_ELEMENTNOTAVAILABLE;
        if (direction == NavigateDirection_NextSibling) return own + 1 == all.end() ? S_OK : MakePart(tree_, (own + 1)->key).CopyTo(to);
        return own == all.begin() ? S_OK : MakePart(tree_, (own - 1)->key).CopyTo(to);
    }
    IFACEMETHODIMP GetRuntimeId(SAFEARRAY** id) override {
        int parts[] = {UiaAppendRuntimeId, tree_->NumberOf(key_)};
        *id = SafeArrayCreateVector(VT_I4, 0, 2);
        if (!*id) return E_OUTOFMEMORY;
        for (LONG index = 0; index < 2; ++index) SafeArrayPutElement(*id, &index, &parts[index]);
        return S_OK;
    }
    IFACEMETHODIMP get_BoundingRectangle(UiaRect* area) override {
        const AccessibleItem* item = Item();
        if (!item) return UIA_E_ELEMENTNOTAVAILABLE;
        *area = OnScreen(tree_->window, item->area);
        return S_OK;
    }
    IFACEMETHODIMP GetEmbeddedFragmentRoots(SAFEARRAY** roots) override { return *roots = nullptr, S_OK; }
    IFACEMETHODIMP SetFocus() override { return S_OK; }
    IFACEMETHODIMP get_FragmentRoot(IRawElementProviderFragmentRoot** root) override { return MakeRoot(tree_).CopyTo(root); }

    // What can be done with it
    IFACEMETHODIMP Invoke() override { return Act(); }
    IFACEMETHODIMP Toggle() override { return Act(); }
    IFACEMETHODIMP get_ToggleState(ToggleState* state) override {
        const AccessibleItem* item = Item();
        if (!item) return UIA_E_ELEMENTNOTAVAILABLE;
        *state = item->isOn ? ToggleState_On : ToggleState_Off;
        return S_OK;
    }
    IFACEMETHODIMP Select() override { return Act(); }
    IFACEMETHODIMP AddToSelection() override { return UIA_E_INVALIDOPERATION; }
    IFACEMETHODIMP RemoveFromSelection() override { return UIA_E_INVALIDOPERATION; }
    IFACEMETHODIMP get_IsSelected(BOOL* is) override {
        const AccessibleItem* item = Item();
        if (!item) return UIA_E_ELEMENTNOTAVAILABLE;
        *is = item->isOn;
        return S_OK;
    }
    IFACEMETHODIMP get_SelectionContainer(IRawElementProviderSimple** container) override { return *container = nullptr, S_OK; }
    IFACEMETHODIMP SetValue(LPCWSTR) override { return UIA_E_INVALIDOPERATION; }
    IFACEMETHODIMP get_Value(BSTR* told) override {
        const AccessibleItem* item = Item();
        if (!item) return UIA_E_ELEMENTNOTAVAILABLE;
        *told = SysAllocString(ToWide(item->value).c_str());
        return S_OK;
    }
    IFACEMETHODIMP get_IsReadOnly(BOOL* is) override { return *is = TRUE, S_OK; }

private:
    const AccessibleItem* Item() const { return tree_->window ? tree_->Find(key_) : nullptr; }
    /// Later: what it does may show something that waits for the user, and the reader waits for this.
    HRESULT Act() {
        const AccessibleItem* item = Item();
        if (!item) return UIA_E_ELEMENTNOTAVAILABLE;
        if (!item->act) return UIA_E_INVALIDOPERATION;
        tree_->run(item->act);
        return S_OK;
    }

    const std::shared_ptr<Tree> tree_;
    const std::string key_;
};

class Root : public RuntimeClass<RuntimeClassFlags<ClassicCom>, IRawElementProviderSimple, IRawElementProviderFragment, IRawElementProviderFragmentRoot> {
public:
    explicit Root(std::shared_ptr<Tree> tree) : tree_(std::move(tree)) {}

    IFACEMETHODIMP get_ProviderOptions(ProviderOptions* options) override { return *options = kOptions, S_OK; }
    IFACEMETHODIMP GetPatternProvider(PATTERNID, IUnknown** provider) override { return *provider = nullptr, S_OK; }
    IFACEMETHODIMP GetPropertyValue(PROPERTYID property, VARIANT* told) override {
        VariantInit(told);
        if (property == UIA_ControlTypePropertyId) *told = Said(long(UIA_WindowControlTypeId));
        if (property == UIA_NamePropertyId) *told = Said(std::string(channel::kAppName));
        return S_OK;
    }
    IFACEMETHODIMP get_HostRawElementProvider(IRawElementProviderSimple** provider) override {
        *provider = nullptr;
        return tree_->window ? UiaHostProviderFromHwnd(tree_->window, provider) : UIA_E_ELEMENTNOTAVAILABLE;
    }

    IFACEMETHODIMP Navigate(NavigateDirection direction, IRawElementProviderFragment** to) override {
        *to = nullptr;
        const auto& all = tree_->Items();
        if (all.empty()) return S_OK;
        if (direction == NavigateDirection_FirstChild) return MakePart(tree_, all.front().key).CopyTo(to);
        if (direction == NavigateDirection_LastChild) return MakePart(tree_, all.back().key).CopyTo(to);
        return S_OK;
    }
    IFACEMETHODIMP GetRuntimeId(SAFEARRAY** id) override { return *id = nullptr, S_OK; }
    IFACEMETHODIMP get_BoundingRectangle(UiaRect* area) override {
        if (!tree_->window) return UIA_E_ELEMENTNOTAVAILABLE;
        RECT client{};
        GetClientRect(tree_->window, &client);
        *area = OnScreen(tree_->window, {0, 0, float(client.right), float(client.bottom)});
        return S_OK;
    }
    IFACEMETHODIMP GetEmbeddedFragmentRoots(SAFEARRAY** roots) override { return *roots = nullptr, S_OK; }
    IFACEMETHODIMP SetFocus() override { return S_OK; }
    IFACEMETHODIMP get_FragmentRoot(IRawElementProviderFragmentRoot** root) override { return AddRef(), *root = this, S_OK; }

    IFACEMETHODIMP ElementProviderFromPoint(double x, double y, IRawElementProviderFragment** part) override {
        *part = nullptr;
        if (!tree_->window) return UIA_E_ELEMENTNOTAVAILABLE;
        POINT at{LONG(x), LONG(y)};
        ScreenToClient(tree_->window, &at);
        const auto& all = tree_->Items();
        const auto found = std::find_if(all.rbegin(), all.rend(), [&](const AccessibleItem& one) { return !one.isOutOfSight && one.area.Contains({float(at.x), float(at.y)}); });
        return found == all.rend() ? S_OK : MakePart(tree_, found->key).CopyTo(part);
    }
    IFACEMETHODIMP GetFocus(IRawElementProviderFragment** part) override {
        *part = nullptr;
        for (const AccessibleItem& one : tree_->Items())
            if (one.isFocused) return MakePart(tree_, one.key).CopyTo(part);
        return S_OK;
    }

private:
    const std::shared_ptr<Tree> tree_;
};

ComPtr<IRawElementProviderFragment> MakePart(const std::shared_ptr<Tree>& tree, const std::string& key) { return Microsoft::WRL::Make<Part>(tree, key); }
ComPtr<IRawElementProviderFragmentRoot> MakeRoot(const std::shared_ptr<Tree>& tree) { return Microsoft::WRL::Make<Root>(tree); }

template <typename Provider>
ComPtr<IRawElementProviderSimple> Simple(const ComPtr<Provider>& provider) {
    ComPtr<IRawElementProviderSimple> simple;
    provider.As(&simple);
    return simple;
}

}

Accessibility::Accessibility(HWND window, std::function<std::vector<AccessibleItem>()> read, std::function<void(std::function<void()>)> run) : tree_(std::make_shared<Tree>()) {
    tree_->window = window;
    tree_->read = std::move(read);
    tree_->run = std::move(run);
}

Accessibility::~Accessibility() {
    UiaReturnRawElementProvider(tree_->window, 0, 0, nullptr);
    tree_->window = nullptr;
    // What the window gave goes with it.
    tree_->items.clear();
    tree_->read = nullptr;
    tree_->run = nullptr;
}

LRESULT Accessibility::Answer(WPARAM first, LPARAM second) { return UiaReturnRawElementProvider(tree_->window, first, second, Simple(MakeRoot(tree_)).Get()); }

void Accessibility::Drawn() {
    tree_->isStale = true;
    if (!UiaClientsAreListening()) return;
    std::set<std::string> now;
    for (const AccessibleItem& one : tree_->Items()) now.insert(one.key);
    if (now == tree_->told) return;
    tree_->told = std::move(now);
    UiaRaiseStructureChangedEvent(Simple(MakeRoot(tree_)).Get(), StructureChangeType_ChildrenInvalidated, nullptr, 0);
}

void Accessibility::Focused(const std::string& key) {
    tree_->isStale = true;
    if (UiaClientsAreListening() && tree_->Find(key)) UiaRaiseAutomationEvent(Simple(MakePart(tree_, key)).Get(), UIA_AutomationFocusChangedEventId);
}

void Accessibility::Say(const std::string& words) {
    if (!UiaClientsAreListening()) return;
    const BSTR text = SysAllocString(ToWide(words).c_str()), kind = SysAllocString(L"notice");
    UiaRaiseNotificationEvent(Simple(MakeRoot(tree_)).Get(), NotificationKind_Other, NotificationProcessing_All, text, kind);
    SysFreeString(text), SysFreeString(kind);
}

void Accessibility::Name(HWND field, const std::string& name) {
    ComPtr<IAccPropServices> services;
    if (SUCCEEDED(CoCreateInstance(CLSID_AccPropServices, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&services)))) services->SetHwndPropStr(field, DWORD(OBJID_CLIENT), CHILDID_SELF, PROPID_ACC_NAME, ToWide(name).c_str());
}

}
