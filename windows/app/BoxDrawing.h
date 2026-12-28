#pragma once
#include "Canvas.h"

namespace agentterm::boxes {

/// Whether a character is a line, a block or an arrow that has to meet its neighbours: these are
/// drawn to the pixel. A font's own leave gaps wherever a cell is not exactly as it was designed.
bool IsDrawn(char32_t character);
void Draw(Canvas& to, char32_t character, const Rect& cell, Color color, float scale);

}
