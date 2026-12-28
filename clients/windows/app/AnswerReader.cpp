#include "AnswerReader.h"

// elssrvc.h needs what elscore.h defines.
#include <elscore.h>
#include <elssrvc.h>

#include <optional>

#include "SpokenAnswer.h"
#include "Text.h"

namespace agentterm {

using Microsoft::WRL::ComPtr;

namespace {

/// The language most of a text is in, "vi"; Windows' own when that is not clear.
std::wstring LanguageOf(const std::wstring& text) {
    std::wstring language;
    MAPPING_ENUM_OPTIONS which{sizeof which};
    GUID detection = ELS_GUID_LANGUAGE_DETECTION;
    which.pGuid = &detection;
    MAPPING_SERVICE_INFO* services = nullptr;
    DWORD count = 0;
    if (SUCCEEDED(MappingGetServices(&which, &services, &count)) && count > 0) {
        MAPPING_PROPERTY_BAG found{sizeof found};
        if (SUCCEEDED(MappingRecognizeText(services, text.c_str(), DWORD(text.size()), 0, nullptr, &found))) {
            // The likeliest first, of a list of strings.
            if (found.dwRangesCount > 0 && found.prgResultRanges[0].pData) language = static_cast<const wchar_t*>(found.prgResultRanges[0].pData);
            MappingFreePropertyBag(&found);
        }
    }
    if (services) MappingFreeServices(services);
    if (!language.empty()) return language;
    wchar_t own[LOCALE_NAME_MAX_LENGTH] = {};
    GetUserDefaultLocaleName(own, LOCALE_NAME_MAX_LENGTH);
    return own;
}

/// A voice of a language, one of the user's own region where there is one.
ComPtr<ISpObjectToken> VoiceFor(const std::wstring& language) {
    const LANGID wanted = LANGIDFROMLCID(LocaleNameToLCID(language.c_str(), LOCALE_ALLOW_NEUTRAL_NAMES));
    ComPtr<ISpObjectToken> best;
    // The voices Windows' own settings add, then those of older programs.
    for (const wchar_t* place : {L"HKEY_LOCAL_MACHINE\\SOFTWARE\\Microsoft\\Speech_OneCore\\Voices", SPCAT_VOICES}) {
        ComPtr<ISpObjectTokenCategory> category;
        ComPtr<IEnumSpObjectTokens> voices;
        if (FAILED(CoCreateInstance(CLSID_SpObjectTokenCategory, nullptr, CLSCTX_ALL, IID_PPV_ARGS(&category)))) return nullptr;
        if (FAILED(category->SetId(place, FALSE)) || FAILED(category->EnumTokens(nullptr, nullptr, &voices)) || !voices) continue;
        ComPtr<ISpObjectToken> voice;
        while (voices->Next(1, voice.ReleaseAndGetAddressOf(), nullptr) == S_OK) {
            ComPtr<ISpDataKey> attributes;
            wchar_t* spoken = nullptr;
            if (FAILED(voice->OpenKey(L"Attributes", &attributes)) || FAILED(attributes->GetStringValue(L"Language", &spoken))) continue;
            // "409;9"
            const LANGID its = LANGID(wcstoul(spoken, nullptr, 16));
            CoTaskMemFree(spoken);
            if (PRIMARYLANGID(its) != PRIMARYLANGID(wanted)) continue;
            if (its == GetUserDefaultLangID()) return voice;
            if (!best) best = voice;
        }
        if (best) return best;
    }
    return nullptr;
}

std::string NameOf(const std::wstring& language) {
    wchar_t name[128] = {};
    GetLocaleInfoEx(language.c_str(), LOCALE_SENGLISHLANGUAGENAME, name, 128);
    return ToUtf8(name[0] ? name : language.c_str());
}

}

std::string AnswerReader::Read(const std::string& answer) {
    Stop();
    std::wstring text;
    for (const std::string& paragraph : SpokenParagraphs(answer)) text += ToWide(paragraph) + L"\n\n";
    if (text.empty()) return kOnlyCode;
    const std::wstring language = LanguageOf(text);
    const ComPtr<ISpObjectToken> token = VoiceFor(language);
    if (!token) return "Windows has no voice for " + NameOf(language) + ". Add one in Windows' Settings > Time & language > Speech.";
    ComPtr<ISpVoice> voice;
    HRESULT result = CoCreateInstance(CLSID_SpVoice, nullptr, CLSCTX_ALL, IID_PPV_ARGS(&voice));
    if (SUCCEEDED(result)) result = voice->SetVoice(token.Get());
    if (SUCCEEDED(result)) result = voice->SetNotifyWindowMessage(window_, message_, 0, 0);
    if (SUCCEEDED(result)) result = voice->SetInterest(SPFEI(SPEI_END_INPUT_STREAM), SPFEI(SPEI_END_INPUT_STREAM));
    if (SUCCEEDED(result)) result = voice->Speak(text.c_str(), SPF_ASYNC | SPF_IS_NOT_XML, nullptr);
    if (FAILED(result)) {
        char code[16];
        snprintf(code, sizeof code, "0x%08lx", static_cast<unsigned long>(result));
        return std::string("The answer could not be read aloud: Windows said ") + code + ". Look at the sound output, then try again.";
    }
    voice_ = std::move(voice);
    return {};
}

void AnswerReader::Stop() {
    if (!voice_) return;
    voice_->SetNotifySink(nullptr);
    voice_->Speak(nullptr, SPF_ASYNC | SPF_PURGEBEFORESPEAK, nullptr);
    voice_.Reset();
}

void AnswerReader::Told() {
    if (!voice_) return;
    SPVOICESTATUS status{};
    // An earlier one's end may be told of while the next is read.
    if (SUCCEEDED(voice_->GetStatus(&status, nullptr)) && status.dwRunningState == SPRS_DONE) Stop();
}

}
