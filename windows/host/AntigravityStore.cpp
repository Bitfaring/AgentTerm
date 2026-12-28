#include "AntigravityStore.h"

#include <winsqlite/winsqlite3.h>

#include <memory>

#include "Files.h"
#include "Protocol.h"
#include "Text.h"

namespace agentterm::antigravity_store {

namespace {

struct Closing {
    void operator()(sqlite3* store) const { sqlite3_close(store); }
    void operator()(sqlite3_stmt* statement) const { sqlite3_finalize(statement); }
};

std::string TextAt(sqlite3_stmt* statement, int column) {
    const auto* text = sqlite3_column_type(statement, column) == SQLITE_TEXT ? sqlite3_column_text(statement, column) : nullptr;
    return text ? reinterpret_cast<const char*>(text) : "";
}

int DigitOf(char sign) {
    if (sign >= '0' && sign <= '9') return sign - '0';
    const char small = char(sign | 0x20);
    return small >= 'a' && small <= 'f' ? small - 'a' + 10 : -1;
}

std::string Escaped(const std::string& path) {
    std::string text;
    for (const char sign : path) {
        if (isalnum(uint8_t(sign)) || std::string_view("/:._-~").find(sign) != std::string_view::npos) text += sign;
        else text += "%", text += "0123456789ABCDEF"[uint8_t(sign) >> 4], text += "0123456789ABCDEF"[uint8_t(sign) & 15];
    }
    return text;
}

std::string FolderOf(const std::string& address) {
    constexpr std::string_view kFile = "file:///";
    if (!address.starts_with(kFile)) return {};
    std::string path;
    for (size_t index = kFile.size(); index < address.size(); ++index) {
        const int high = address[index] == '%' && index + 2 < address.size() ? DigitOf(address[index + 1]) : -1;
        const int low = high >= 0 ? DigitOf(address[index + 2]) : -1;
        if (low < 0) {
            path += address[index];
            continue;
        }
        path += char(high * 16 + low);
        index += 2;
    }
    return NormalizedPath(path);
}

std::vector<std::string> FoldersOf(const Json& addresses) {
    std::vector<std::string> folders;
    if (!addresses.is_array()) return folders;
    for (const Json& address : addresses)
        if (address.is_string())
            if (std::string folder = FolderOf(address); !folder.empty()) folders.push_back(std::move(folder));
    return folders;
}

std::string TextIn(const Json& json, const char* key) {
    const auto found = json.is_object() ? json.find(key) : json.end();
    return json.is_object() && found != json.end() && found->is_string() ? found->get<std::string>() : std::string();
}

}

std::vector<std::string> FoldersIn(const std::string& addresses) {
    const auto list = ParseJson(addresses);
    return list ? FoldersOf(*list) : std::vector<std::string>();
}

std::vector<Row> ReadOldList(const std::filesystem::path& file) {
    const auto root = ParseJson(ReadText(file).value_or(""));
    std::vector<Row> rows;
    if (!root || !root->is_object() || !root->contains("conversations") || !(*root)["conversations"].is_object()) return rows;
    for (const auto& [id, entry] : (*root)["conversations"].items()) {
        if (!entry.is_object() || entry.value("is_internal", Json()) == true || !entry.contains("summary")) continue;
        const Json& summary = entry["summary"];
        if (!summary.is_object() || summary.value("Internal", Json()) == true) continue;
        Row row{id, TextIn(summary, "Title"), TextIn(summary, "Preview"), FoldersOf(summary.value("WorkspaceURIs", Json()))};
        if (!row.folders.empty()) rows.push_back(std::move(row));
    }
    return rows;
}

std::vector<Row> Read(const std::filesystem::path& file) {
    std::error_code error;
    const auto modified = std::filesystem::last_write_time(file, error);
    if (error) return {};
    sqlite3* opened = nullptr;
    const std::string address = "file:///" + Escaped(FromPath(file)) + "?mode=ro&immutable=1";
    const int result = sqlite3_open_v2(address.c_str(), &opened, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX, nullptr);
    const std::unique_ptr<sqlite3, Closing> store(opened);
    if (result != SQLITE_OK) return {};
    sqlite3_stmt* prepared = nullptr;
    // A store without one of the columns is of a version not known here.
    if (sqlite3_prepare_v2(store.get(), "SELECT conversation_id, title, preview, workspace_uris FROM conversation_summaries", -1, &prepared, nullptr) != SQLITE_OK) return {};
    const std::unique_ptr<sqlite3_stmt, Closing> statement(prepared);
    std::vector<Row> rows;
    int step = 0;
    while ((step = sqlite3_step(statement.get())) == SQLITE_ROW)
        if (Row row{TextAt(prepared, 0), TextAt(prepared, 1), TextAt(prepared, 2), FoldersIn(TextAt(prepared, 3))}; !row.id.empty() && !row.folders.empty()) rows.push_back(std::move(row));
    // Read without a lock, so only as good as the file was still. It is looked at again soon.
    if (step != SQLITE_DONE || std::filesystem::last_write_time(file, error) != modified) return {};
    return rows;
}

}
