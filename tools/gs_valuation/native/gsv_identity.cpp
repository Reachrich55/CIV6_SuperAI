#include "gsv_identity.h"
#include <bcrypt.h>
#include <array>
#include <vector>
#include <cstdio>

#pragma comment(lib, "bcrypt.lib")
namespace gsv {
std::wstring ModulePath(HMODULE module) {
  std::wstring out(32768, L'\0');
  DWORD n=GetModuleFileNameW(module, out.data(), static_cast<DWORD>(out.size()));
  if (!n || n>=out.size()) return {};
  out.resize(n); return out;
}
std::string Sha256File(const std::wstring& path) {
  HANDLE f=CreateFileW(path.c_str(),GENERIC_READ,FILE_SHARE_READ|FILE_SHARE_WRITE|FILE_SHARE_DELETE,
                       nullptr,OPEN_EXISTING,FILE_ATTRIBUTE_NORMAL,nullptr);
  if (f==INVALID_HANDLE_VALUE) return {};
  BCRYPT_ALG_HANDLE algorithm=nullptr; BCRYPT_HASH_HANDLE hash=nullptr;
  DWORD size=0,ret=0;
  std::string result;
  if (BCryptOpenAlgorithmProvider(&algorithm,BCRYPT_SHA256_ALGORITHM,nullptr,0)<0) goto done;
  if (BCryptGetProperty(algorithm,BCRYPT_OBJECT_LENGTH,reinterpret_cast<PUCHAR>(&size),sizeof(size),&ret,0)<0) goto done;
  {
    std::vector<BYTE> object(size);
    if (BCryptCreateHash(algorithm,&hash,object.data(),size,nullptr,0,0)<0) goto done;
    std::array<BYTE,65536> buffer{}; DWORD count=0; BOOL ok=FALSE;
    while ((ok=ReadFile(f,buffer.data(),static_cast<DWORD>(buffer.size()),&count,nullptr)) && count>0) {
      if (BCryptHashData(hash,buffer.data(),count,0)<0) goto done;
    }
    if (!ok) goto done;
    std::array<BYTE,32> digest{};
    if (BCryptFinishHash(hash,digest.data(),static_cast<ULONG>(digest.size()),0)<0) goto done;
    char hex[65]{};
    for (size_t i=0;i<digest.size();++i) std::snprintf(hex+i*2,3,"%02x",digest[i]);
    result=hex;
  }
done:
  if (hash) BCryptDestroyHash(hash);
  if (algorithm) BCryptCloseAlgorithmProvider(algorithm,0);
  CloseHandle(f);
  return result;
}
bool KnownModulePair(HMODULE* core) {
  auto exe=ModulePath(nullptr); if (exe.empty() || Sha256File(exe)!=kExeHash) return false;
  auto havok=GetModuleHandleW(kHavok);
  if (!havok || Sha256File(ModulePath(havok))!=kHavokHash) return false;
  HMODULE proxy=GetModuleHandleW(kCoreFix);
  HMODULE official=GetModuleHandleW(kCoreOfficial);
  if (!proxy && !official) return false;
  if (proxy && !kCoreFixRuntimeCertified) return false;
  if (proxy && Sha256File(ModulePath(proxy))!=kCoreFixHash) return false;
  if (official && Sha256File(ModulePath(official))!=kOfficialHash) return false;
  if (core) *core=proxy?proxy:official;
  return true;
}
} // namespace gsv
