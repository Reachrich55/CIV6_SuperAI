#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <sddl.h>
#include <string>
#include <array>
#include <mutex>
#include <condition_variable>
#include <chrono>
#include <optional>
#include <cstddef>
#include <atomic>
#include "gsv_protocol.h"
#include "gsv_identity.h"
#include "gsv_timeout_gate.h"
#include "gsv_pipe_io.h"

#pragma comment(lib, "advapi32.lib")
namespace {
using LuaPcall=int (__cdecl*)(void*,int,int,int);
using LuaGetField=void (__cdecl*)(void*,int,const char*);
using LuaGetTop=int (__cdecl*)(void*);
using LuaPushInt=void (__cdecl*)(void*,int);
using LuaPushNil=void (__cdecl*)(void*);
using LuaPushFString=const char* (__cdecl*)(void*,const char*,...);
using LuaToLString=const char* (__cdecl*)(void*,int,size_t*);
using LuaSetTop=void (__cdecl*)(void*,int);
using LuaType=int (__cdecl*)(void*,int);
constexpr char kPcallName[]="?lua_pcall@@YAHPEAUlua_State@@HHH@Z";
constexpr int kGlobalIndex=-10002; // Lua 5.1 macro; guarded by exact Havok hash.
constexpr int kLuaString=4,kLuaTable=5,kLuaFunction=6;
std::atomic<LuaPcall> originalPcall{nullptr};
LuaGetField luaGetField=nullptr;
LuaGetTop luaGetTop=nullptr;
LuaPushInt luaPushInt=nullptr;
LuaPushNil luaPushNil=nullptr;
LuaPushFString luaPushFString=nullptr;
LuaToLString luaToLString=nullptr;
LuaSetTop luaSetTop=nullptr;
LuaType luaType=nullptr;
thread_local bool inside=false;
std::mutex mutex;
std::condition_variable changed;
gsv::Request pending{};
std::string response;
gsv::TimeoutGate gate;

void pushString(void* state,const char* text) { luaPushFString(state,"%s",text); }
std::optional<std::string> dispatch(void* state,const gsv::Request& req) {
  int top=luaGetTop(state);
  luaGetField(state,kGlobalIndex,"ExposedMembers");
  if (luaType(state,-1)!=kLuaTable) { luaSetTop(state,top);return std::nullopt; }
  luaGetField(state,-1,"GSValuationNativeReadV1");
  if (luaType(state,-1)!=kLuaFunction) { luaSetTop(state,top);return std::nullopt; }
  const char* op=nullptr;
  switch (req.operation) {
    case 1: op="capabilities";break;
    case 2: op="snapshot";break;
    case 3: op="candidates";break;
    case 4: op="evaluate";break;
    case 5: op="snapshot_summary";break;
    case 6: op="snapshot_page";break;
    default: luaSetTop(state,top);return std::nullopt;
  }
  pushString(state,op);luaPushInt(state,req.player);
  if (req.kind[0]) pushString(state,req.kind); else luaPushNil(state);
  if (req.subject>=0) luaPushInt(state,req.subject); else luaPushNil(state);
  if (req.key[0]) pushString(state,req.key); else luaPushNil(state);
  if (req.plot>=0) luaPushInt(state,req.plot); else luaPushNil(state);
  int status=originalPcall.load(std::memory_order_acquire)(state,6,1,0);
  std::string result;
  if (status==0 && luaType(state,-1)==kLuaString) {
    size_t length=0;const char* data=luaToLString(state,-1,&length);
    if (data && length<=gsv::kMaxResponse) result.assign(data,length);
    else result=R"({"error":"response_too_large"})";
  } else result=R"({"error":"lua_dispatch_failed"})";
  luaSetTop(state,top);
  return result;
}
int __cdecl hookedPcall(void* state,int args,int results,int errorFunction) {
  int status=originalPcall.load(std::memory_order_acquire)(state,args,results,errorFunction);
  if (inside) return status;
  gsv::Request local{};std::uint64_t job=0;
  {
    std::lock_guard<std::mutex> lock(mutex);
    if (!gate.Claim(job)) return status;
    local=pending;
  }
  inside=true;
  std::optional<std::string> answer;
  try { answer=dispatch(state,local); }
  catch (...) { answer=std::string(R"({"error":"lua_bridge_exception"})"); }
  inside=false;
  {
    std::lock_guard<std::mutex> lock(mutex);
    if (gate.Finish(job,answer.has_value())) {
      response=*answer;changed.notify_all();
    }
  }
  return status;
}
template<class T> bool getExport(HMODULE m,const char* name,T& target) {
  target=reinterpret_cast<T>(GetProcAddress(m,name));return target!=nullptr;
}
bool loadLua() {
  HMODULE m=GetModuleHandleW(gsv::kHavok);if (!m) return false;
  return getExport(m,"?lua_getfield@@YAXPEAUlua_State@@HPEBD@Z",luaGetField)
    && getExport(m,"?lua_gettop@@YAHPEAUlua_State@@@Z",luaGetTop)
    && getExport(m,"?lua_pushinteger@@YAXPEAUlua_State@@H@Z",luaPushInt)
    && getExport(m,"?lua_pushnil@@YAXPEAUlua_State@@@Z",luaPushNil)
    && getExport(m,"?lua_pushfstring@@YAPEBDPEAUlua_State@@PEBDZZ",luaPushFString)
    && getExport(m,"?lua_tolstring@@YAPEBDPEAUlua_State@@HPEA_K@Z",luaToLString)
    && getExport(m,"?lua_settop@@YAXPEAUlua_State@@H@Z",luaSetTop)
    && getExport(m,"?lua_type@@YAHPEAUlua_State@@H@Z",luaType);
}
bool hookIAT(HMODULE module) {
  if (!module) return false;
  auto* base=reinterpret_cast<std::byte*>(module);
  auto* dos=reinterpret_cast<IMAGE_DOS_HEADER*>(base);
  if (dos->e_magic!=IMAGE_DOS_SIGNATURE || dos->e_lfanew<=0) return false;
  auto* nt=reinterpret_cast<IMAGE_NT_HEADERS64*>(base+dos->e_lfanew);
  if (nt->Signature!=IMAGE_NT_SIGNATURE || nt->OptionalHeader.Magic!=IMAGE_NT_OPTIONAL_HDR64_MAGIC) return false;
  auto entry=nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT];
  if (!entry.VirtualAddress || !entry.Size) return false;
  auto* imports=reinterpret_cast<IMAGE_IMPORT_DESCRIPTOR*>(base+entry.VirtualAddress);
  for (auto* d=imports;d->Name;++d) {
    const char* dll=reinterpret_cast<const char*>(base+d->Name);
    if (_stricmp(dll,"HavokScript_FinalRelease.dll")!=0 || !d->OriginalFirstThunk) continue;
    auto* names=reinterpret_cast<IMAGE_THUNK_DATA64*>(base+d->OriginalFirstThunk);
    auto* slots=reinterpret_cast<IMAGE_THUNK_DATA64*>(base+d->FirstThunk);
    for (size_t i=0;names[i].u1.AddressOfData;++i) {
      if (IMAGE_SNAP_BY_ORDINAL64(names[i].u1.Ordinal)) continue;
      auto* byName=reinterpret_cast<IMAGE_IMPORT_BY_NAME*>(base+names[i].u1.AddressOfData);
      if (std::strcmp(reinterpret_cast<const char*>(byName->Name),kPcallName)!=0) continue;
      void** target=reinterpret_cast<void**>(&slots[i].u1.Function);
      DWORD old=0;if (!VirtualProtect(target,sizeof(void*),PAGE_READWRITE,&old)) return false;
      void* prior=*target;
      LuaPcall known=originalPcall.load(std::memory_order_acquire);
      if (!prior || prior==reinterpret_cast<void*>(&hookedPcall) ||
          (known && known!=reinterpret_cast<LuaPcall>(prior))) {
        DWORD ignored=0;VirtualProtect(target,sizeof(void*),old,&ignored);return false;
      }
      originalPcall.store(reinterpret_cast<LuaPcall>(prior),std::memory_order_release);
      void* exchanged=InterlockedCompareExchangePointer(target,reinterpret_cast<void*>(&hookedPcall),prior);
      DWORD ignored=0;VirtualProtect(target,sizeof(void*),old,&ignored);
      return exchanged==prior;
    }
  }
  return false;
}
PSECURITY_DESCRIPTOR localUserOnly() {
  HANDLE token=nullptr; if (!OpenProcessToken(GetCurrentProcess(),TOKEN_QUERY,&token)) return nullptr;
  DWORD n=0;GetTokenInformation(token,TokenUser,nullptr,0,&n);
  std::string buffer(n,'\0');
  if (!GetTokenInformation(token,TokenUser,buffer.data(),n,&n)) { CloseHandle(token);return nullptr; }
  LPWSTR sid=nullptr;auto* user=reinterpret_cast<TOKEN_USER*>(buffer.data());
  if (!ConvertSidToStringSidW(user->User.Sid,&sid)) { CloseHandle(token);return nullptr; }
  std::wstring sddl=L"D:P(A;;GA;;;"+std::wstring(sid)+L")";
  LocalFree(sid);CloseHandle(token);
  PSECURITY_DESCRIPTOR descriptor=nullptr;
  if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl.c_str(),SDDL_REVISION_1,&descriptor,nullptr)) return nullptr;
  return descriptor;
}
DWORD WINAPI run(LPVOID) {
  HMODULE core=nullptr;
  for (int i=0;i<100;++i) {
    if (GetModuleHandleW(gsv::kHavok) &&
        (GetModuleHandleW(gsv::kCoreOfficial) || GetModuleHandleW(gsv::kCoreFix))) break;
    Sleep(100);
  }
  if (!gsv::KnownModulePair(&core) || !loadLua()) return 0;
  // CoreFix is a proxy that does not import HavokScript. Hook the game EXE,
  // and also the original XP2 module if it is loaded alongside the proxy.
  if (!hookIAT(GetModuleHandleW(nullptr))) return 0;
  HMODULE official=GetModuleHandleW(gsv::kCoreOfficial);
  if (official && gsv::Sha256File(gsv::ModulePath(official))==gsv::kOfficialHash) hookIAT(official);
  auto sd=localUserOnly();if (!sd) return 0;
  SECURITY_ATTRIBUTES security={sizeof(security),sd,FALSE};
  std::wstring name=L"\\\\.\\pipe\\GSValuationV1."+std::to_wstring(GetCurrentProcessId());
  while (true) {
    HANDLE pipe=CreateNamedPipeW(name.c_str(),PIPE_ACCESS_DUPLEX|FILE_FLAG_OVERLAPPED,
      PIPE_TYPE_BYTE|PIPE_READMODE_BYTE|PIPE_WAIT|PIPE_REJECT_REMOTE_CLIENTS,1,
      gsv::kMaxResponse+4,sizeof(gsv::Request),0,&security);
    if (pipe==INVALID_HANDLE_VALUE) break;
    bool connected=gsv::PipeConnect(pipe);
    if (connected) {
      gsv::Request input{};
      std::string output;
      bool received=gsv::PipeRead(pipe,&input,sizeof(input),GetTickCount64()+gsv::kPipeIoTimeoutMs);
      if (received && !gsv::ValidRequest(input)) output=R"({"error":"invalid_request"})";
      else if (received) {
        std::unique_lock<std::mutex> lock(mutex);
        if (gate.poisoned) output=R"({"error":"bridge_poisoned_after_timeout"})";
        else if (gate.busy) output=R"({"error":"busy"})";
        else if (gate.Begin()) {
          pending=input;response.clear();
          bool ready=changed.wait_for(lock,std::chrono::seconds(5),[]{return gate.done;});
          output=ready?response:R"({"error":"game_thread_timeout"})";
          if (ready) gate.Release();
          else gate.Timeout();
        }
      }
      if (received && output.size()<=gsv::kMaxResponse) {
        const std::uint32_t length=static_cast<std::uint32_t>(output.size());
        const ULONGLONG deadline=GetTickCount64()+gsv::kPipeIoTimeoutMs;
        if (gsv::PipeWrite(pipe,&length,sizeof(length),deadline) &&
            gsv::PipeWrite(pipe,output.data(),length,deadline)) {
          std::uint32_t ack=0;
          if (!gsv::PipeRead(pipe,&ack,sizeof(ack),GetTickCount64()+gsv::kPipeIoTimeoutMs)
              || ack!=gsv::kResponseAck) {
            // The peer did not confirm receipt; do not keep this pipe open.
          }
        }
      }
      DisconnectNamedPipe(pipe);
    }
    CloseHandle(pipe);
  }
  LocalFree(sd);
  return 0;
}
} // namespace
extern "C" __declspec(dllexport) unsigned GSV_BridgeProtocolVersion() { return gsv::kVersion; }
BOOL WINAPI DllMain(HINSTANCE instance,DWORD reason,LPVOID) {
  if (reason==DLL_PROCESS_ATTACH) {
    DisableThreadLibraryCalls(instance);
    HANDLE worker=CreateThread(nullptr,0,run,nullptr,0,nullptr);
    if (worker) CloseHandle(worker);
  }
  return TRUE;
}
