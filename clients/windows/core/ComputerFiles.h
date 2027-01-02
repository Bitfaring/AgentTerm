#pragma once
#include <cstdint>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

#include "Bytes.h"
#include "Json.h"

// What a device asks of this computer's files and web servers, and what it is told. As
// clients/Sources/AgentTermProtocol/Wire/ComputerFiles.swift, whose words these are.

namespace agentterm {

/// A file as a device asked to read it: what is in it, or why it is not shown.
struct FileRead {
    /// Whole, once it is known which file was meant.
    std::string path;
    std::optional<Bytes> data;
    std::optional<double> modifiedAt;
    std::optional<std::string> problem;
};
void to_json(Json& json, const FileRead& value);

/// What a device can read of a computer's files.
enum class ReadableKind { Markdown, Picture };
std::optional<ReadableKind> ReadableKindOf(std::string_view path);
/// The largest that is sent, in bytes.
size_t MostOf(ReadableKind kind);

/// Where a path that stands in a terminal may be, in the order it is looked for: whole, from "~", or
/// in each of the folders. With slashes, and not normalized.
std::vector<std::string> PlacesOf(std::string written, const std::vector<std::string>& folders, const std::string& home);

namespace sent_picture {

/// The largest a host takes, in bytes.
inline constexpr size_t kMost = 10 * 1024 * 1024;
/// The ending its first bytes ask for. Nothing for what is no picture that every agent reads.
std::optional<std::string> EndingOf(ByteView data);

}

/// The bytes of connections to this computer's web servers, each way.
namespace web_tunnel {

/// What a side has sent of one connection and the other has not said it took is never more.
inline constexpr size_t kWindow = 256 * 1024;
/// A side says what it took once it is this much.
inline constexpr size_t kTellAfter = kWindow / 4;
/// The largest piece of a connection in one frame.
inline constexpr size_t kPiece = 32 * 1024;
/// How many connections a client has open at once.
inline constexpr size_t kMostOpen = 64;
/// How many other ports are told of with the one asked for.
inline constexpr size_t kMostPorts = 16;

}

/// "2.1 MB", as the Mac's host says it.
std::string SizeWords(uint64_t bytes);

namespace file_words {

inline constexpr const char* kNotFound = "There is no such file on the computer.";
inline constexpr const char* kIsFolder = "That is a folder.";
inline constexpr const char* kNotReadable = "The file could not be read.";
inline constexpr const char* kOtherKind = "Only Markdown files and pictures are shown here.";
inline constexpr const char* kTooManyAtOnce = "Too many files were asked for at once. Try again.";
inline constexpr const char* kNotAPicture = "The picture could not be read.";
std::string TooLarge(uint64_t bytes, size_t most);
std::string PictureTooLarge(size_t bytes);
std::string NotKept(const std::string& reason);

}

namespace web_words {

inline constexpr const char* kNotAllowed = "That port is AgentTerm's own.";
std::string NothingListens(int64_t port, const std::string& computer);

}

}
