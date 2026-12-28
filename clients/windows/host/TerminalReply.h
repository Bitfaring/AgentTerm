#pragma once
#include "Bytes.h"

namespace agentterm {

/// True when `data` is nothing but what an emulator sends by itself: answers to the program's
/// questions, focus changes, the pointer passing over. Such a thing is not the user's typing, and
/// the program is to get it from one client only. As clients/Sources/AgentTermHost/Sessions/TerminalReply.swift.
bool IsTerminalReply(ByteView data);

}
