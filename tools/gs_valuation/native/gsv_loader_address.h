#pragma once
#define WIN32_LEAN_AND_MEAN
#include <windows.h>

namespace gsv {
inline LPTHREAD_START_ROUTINE RemoteLoadLibraryAddress(HMODULE remoteKernel,
                                                        HMODULE remoteKernelBase) {
  HMODULE kernel=GetModuleHandleW(L"kernel32.dll");
  FARPROC function=kernel?GetProcAddress(kernel,"LoadLibraryW"):nullptr;
  HMODULE owner=nullptr;
  if (!function || !GetModuleHandleExW(
        GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS|GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
        reinterpret_cast<LPCWSTR>(function),&owner)) return nullptr;
  const HMODULE kernelBase=GetModuleHandleW(L"kernelbase.dll");
  HMODULE remote=owner==kernel?remoteKernel:owner==kernelBase?remoteKernelBase:nullptr;
  if (!remote) return nullptr;
  auto offset=reinterpret_cast<const BYTE*>(function)-reinterpret_cast<const BYTE*>(owner);
  return reinterpret_cast<LPTHREAD_START_ROUTINE>(reinterpret_cast<BYTE*>(remote)+offset);
}
} // namespace gsv
