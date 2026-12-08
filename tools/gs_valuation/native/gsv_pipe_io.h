#pragma once
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <cstdint>

namespace gsv {
// These limits cover transport only. A separate five-second gate covers the
// game-thread Lua dispatch. A peer that stops sending or reading cannot hold
// the bridge worker indefinitely.
constexpr DWORD kPipeIoTimeoutMs = 5000;

inline bool PipeTransfer(HANDLE pipe, void* buffer, DWORD length, bool write,
                         ULONGLONG deadline) {
  auto* bytes = static_cast<BYTE*>(buffer);
  while (length) {
    if (GetTickCount64() >= deadline) return false;
    OVERLAPPED operation{};
    operation.hEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    if (!operation.hEvent) return false;
    DWORD transferred = 0;
    BOOL started = write ? WriteFile(pipe, bytes, length, &transferred, &operation)
                         : ReadFile(pipe, bytes, length, &transferred, &operation);
    if (!started) {
      if (GetLastError() != ERROR_IO_PENDING) {
        CloseHandle(operation.hEvent);
        return false;
      }
      const ULONGLONG now = GetTickCount64();
      const DWORD remaining = now >= deadline ? 0 :
        static_cast<DWORD>(deadline - now);
      if (WaitForSingleObject(operation.hEvent, remaining) != WAIT_OBJECT_0) {
        CancelIoEx(pipe, &operation);
        DWORD ignored = 0;
        GetOverlappedResult(pipe, &operation, &ignored, TRUE);
        CloseHandle(operation.hEvent);
        return false;
      }
      if (!GetOverlappedResult(pipe, &operation, &transferred, FALSE)) {
        CloseHandle(operation.hEvent);
        return false;
      }
    }
    CloseHandle(operation.hEvent);
    if (!transferred) return false;
    bytes += transferred;
    length -= transferred;
  }
  return true;
}

inline bool PipeRead(HANDLE pipe, void* buffer, DWORD length, ULONGLONG deadline) {
  return PipeTransfer(pipe, buffer, length, false, deadline);
}
inline bool PipeWrite(HANDLE pipe, const void* buffer, DWORD length, ULONGLONG deadline) {
  return PipeTransfer(pipe, const_cast<void*>(buffer), length, true, deadline);
}
inline bool PipeConnect(HANDLE pipe) {
  OVERLAPPED operation{};
  operation.hEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  if (!operation.hEvent) return false;
  BOOL connected = ConnectNamedPipe(pipe, &operation);
  if (!connected) {
    const DWORD error = GetLastError();
    if (error == ERROR_IO_PENDING) {
      DWORD ignored = 0;
      connected = WaitForSingleObject(operation.hEvent, INFINITE) == WAIT_OBJECT_0 &&
                  GetOverlappedResult(pipe, &operation, &ignored, FALSE);
    } else {
      connected = error == ERROR_PIPE_CONNECTED;
    }
  }
  CloseHandle(operation.hEvent);
  return connected != FALSE;
}
} // namespace gsv
