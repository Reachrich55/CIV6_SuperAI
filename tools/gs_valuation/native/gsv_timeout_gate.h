#pragma once
#include <cstdint>

namespace gsv {
// Used only while holding the bridge mutex. A timed-out Lua dispatch cannot be
// cancelled safely, so the entire injected bridge stays closed until exit.
struct TimeoutGate {
  bool busy=false;
  bool executing=false;
  bool done=false;
  bool poisoned=false;
  std::uint64_t generation=0;

  bool Begin() {
    if (poisoned || busy) return false;
    busy=true;executing=false;done=false;++generation;
    return true;
  }
  bool Claim(std::uint64_t& job) {
    if (poisoned || !busy || executing || done) return false;
    executing=true;job=generation;
    return true;
  }
  bool Finish(std::uint64_t job,bool hasAnswer) {
    if (poisoned || !busy || generation!=job) return false;
    executing=false;
    if (hasAnswer) done=true;
    return hasAnswer;
  }
  void Release() {
    busy=false;executing=false;done=false;++generation;
  }
  void Timeout() {
    poisoned=true;
    Release();
  }
};
} // namespace gsv
