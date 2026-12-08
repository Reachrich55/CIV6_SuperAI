#pragma once
#include <windows.h>
#include <string>

namespace gsv {
constexpr wchar_t kCoreOfficial[] = L"GameCore_XP2_FinalRelease.dll";
constexpr wchar_t kCoreFix[] = L"GameCore_XP2_CoreFix_FinalRelease.dll";
constexpr wchar_t kHavok[] = L"HavokScript_FinalRelease.dll";
constexpr char kExeHash[] = "9d5c0ce047493126a3b0606cabc7f8b03e203c19cf107588784647005045bc39";
constexpr char kOfficialHash[] = "4de40abf7c739f53c1f3f825863ace84dc220e5a42d87620e56fceaf3fbd4dc8";
constexpr char kCoreFixHash[] = "eb1a3e1762f8fef64aaf3c272b79181c0163234bb824231a219293f8b62496ff";
// Static file recognition is insufficient to certify CoreFix against 1.0.12.74.
constexpr bool kCoreFixRuntimeCertified = false;
constexpr char kHavokHash[] = "2504cf1f249107594b579b04405a3315483fb0b09dbef90c55c3f44744af0494";
std::string Sha256File(const std::wstring& path);
std::wstring ModulePath(HMODULE module);
bool KnownModulePair(HMODULE* core);
} // namespace gsv
