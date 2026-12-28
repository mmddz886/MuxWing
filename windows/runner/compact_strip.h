#pragma once
#include <windows.h>
#include <cstdint>
#include <vector>

void SetCompactStrip(DWORD pid, int width, const std::vector<uint8_t>& rgba);
