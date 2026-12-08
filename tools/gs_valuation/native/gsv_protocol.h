#pragma once
#include <cstdint>
#include <cstddef>
#include <cstring>

namespace gsv {
constexpr std::uint32_t kMagic = 0x31565347; // GSV1, little endian
constexpr std::uint32_t kVersion = 1;
constexpr std::uint32_t kMaxResponse = 1024 * 1024;
constexpr std::uint32_t kResponseAck = 0x31564B41; // AKV1, after full body read
enum class Operation : std::uint32_t {
  Capabilities=1, Snapshot=2, Candidates=3, Evaluate=4,
  SnapshotSummary=5, SnapshotPage=6
};
#pragma pack(push, 1)
struct Request {
  std::uint32_t magic;
  std::uint32_t version;
  std::uint32_t operation;
  std::int32_t player;
  std::int32_t subject;
  std::int32_t plot;
  char kind[32];
  char key[128];
};
#pragma pack(pop)
static_assert(sizeof(Request)==184, "GSV protocol size changed");
inline bool ValidToken(const char* value,std::size_t capacity,bool key) {
  std::size_t i=0;
  for (;i<capacity && value[i];++i) {
    const unsigned char c=static_cast<unsigned char>(value[i]);
    if ((c>='0' && c<='9') || (c>='A' && c<='Z') ||
        (c>='a' && c<='z') || c=='_' || (key && c==':')) continue;
    return false;
  }
  if (i==capacity) return false;
  for (++i;i<capacity;++i) if (value[i]) return false;
  return true;
}
inline bool ValidRequest(const Request& r) {
  if (r.magic!=kMagic || r.version!=kVersion || r.operation<1 || r.operation>6) return false;
  if (r.player<0 || r.player>63 || r.subject< -1 || r.plot< -1) return false;
  if (!ValidToken(r.kind,sizeof(r.kind),false) || !ValidToken(r.key,sizeof(r.key),true)) return false;
  if ((r.operation==3 || r.operation==4) && r.kind[0]==0) return false;
  if (r.operation==4 && r.key[0]==0) return false;
  if (r.operation==6) {
    const bool plots=std::strcmp(r.kind,"plots")==0;
    const bool cities=std::strcmp(r.kind,"cities")==0;
    if ((!plots && !cities) || r.subject<0 || r.plot<1 ||
        r.plot>(plots?64:8) || r.key[0]) return false;
  }
  if (r.operation==5 && (r.kind[0] || r.subject!=-1 || r.key[0] || r.plot!=-1)) return false;
  return true;
}
} // namespace gsv
