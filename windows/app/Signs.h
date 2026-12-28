#pragma once
#include "Canvas.h"

namespace agentterm {

/// Whether a sign is one of the app's own (`icons::kFirstOwn` and on).
bool IsOwnSign(const wchar_t* sign);
/// Draws one in the middle of an area, as large as a letter of `size`. `ground` is what shows
/// through a filled one.
void DrawOwnSign(Canvas& to, const wchar_t* sign, const Rect& area, float size, Color color, Color ground);

}
