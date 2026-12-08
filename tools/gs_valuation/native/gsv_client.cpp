#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <tlhelp32.h>
#include <iostream>
#include <string>
#include <vector>
#include <cstdint>
#include <cstring>
#include <limits>
#include "gsv_protocol.h"
#include "gsv_identity.h"
#include "gsv_pipe_io.h"
#include "gsv_loader_address.h"

namespace {
bool pidArgument(const wchar_t* text,DWORD& pid) {
  if (!text || !*text) return false;
  std::uint64_t n=0;
  for (const wchar_t* p=text;*p;++p) {
    if (*p<L'0' || *p>L'9') return false;
    n=n*10+static_cast<unsigned>(*p-L'0');
    if (n>std::numeric_limits<DWORD>::max()) return false;
  }
  if (!n) return false;
  pid=static_cast<DWORD>(n);return true;
}
bool integer(const wchar_t* text,int& value,int min,int max) {
  if (!text || !*text) return false;
  const bool negative=*text==L'-';
  if (negative && min>=0) return false;
  const wchar_t* p=text+(negative?1:0);
  if (!*p) return false;
  std::int64_t n=0;
  const std::int64_t limit=negative?-static_cast<std::int64_t>(min):max;
  for (;*p;++p) {
    if (*p<L'0' || *p>L'9') return false;
    n=n*10+(*p-L'0');
    if (n>limit) return false;
  }
  const std::int64_t signedValue=negative?-n:n;
  if (signedValue<min || signedValue>max) return false;
  value=static_cast<int>(signedValue);return true;
}
bool ascii(const wchar_t* text,char* out,size_t size,bool key) {
  if (!text || wcslen(text)>=size) return false;
  size_t i=0;for (;text[i];++i) {
    auto c=text[i];
    if (c>127 || !(iswalnum(c) || c==L'_' || (key && c==L':'))) return false;
    out[i]=static_cast<char>(c);
  }
  out[i]=0;return true;
}
struct Modules {
  std::wstring exe,havok,core,coreFix;
  HMODULE remoteKernel=nullptr,remoteKernelBase=nullptr;
};
Modules modules(DWORD pid) {
  Modules m;
  HANDLE process=OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION,FALSE,pid);
  if (!process) return m;
  std::wstring path(32768,L'\0');DWORD count=static_cast<DWORD>(path.size());
  if (QueryFullProcessImageNameW(process,0,path.data(),&count)) {path.resize(count);m.exe=path;}
  CloseHandle(process);
  HANDLE snapshot=CreateToolhelp32Snapshot(TH32CS_SNAPMODULE|TH32CS_SNAPMODULE32,pid);
  if (snapshot==INVALID_HANDLE_VALUE) return m;
  MODULEENTRY32W e={sizeof(e)};
  if (Module32FirstW(snapshot,&e)) do {
    if (_wcsicmp(e.szModule,L"kernel32.dll")==0) m.remoteKernel=e.hModule;
    else if (_wcsicmp(e.szModule,L"kernelbase.dll")==0) m.remoteKernelBase=e.hModule;
    else if (_wcsicmp(e.szModule,gsv::kHavok)==0) m.havok=e.szExePath;
    else if (_wcsicmp(e.szModule,gsv::kCoreOfficial)==0) m.core=e.szExePath;
    else if (_wcsicmp(e.szModule,gsv::kCoreFix)==0) m.coreFix=e.szExePath;
  } while (Module32NextW(snapshot,&e));
  CloseHandle(snapshot);return m;
}
bool permitted(const Modules& m) {
  if (m.exe.empty() || gsv::Sha256File(m.exe)!=gsv::kExeHash) return false;
  if (m.havok.empty() || gsv::Sha256File(m.havok)!=gsv::kHavokHash) return false;
  if (m.core.empty() && m.coreFix.empty()) return false;
  if (!m.coreFix.empty() && !gsv::kCoreFixRuntimeCertified) return false;
  if (!m.core.empty() && gsv::Sha256File(m.core)!=gsv::kOfficialHash) return false;
  if (!m.coreFix.empty() && gsv::Sha256File(m.coreFix)!=gsv::kCoreFixHash) return false;
  return true;
}
bool inject(DWORD pid,const Modules& m,const std::wstring& dll) {
  if (!permitted(m) || gsv::Sha256File(dll).empty()) return false;
  HANDLE process=OpenProcess(PROCESS_VM_OPERATION|PROCESS_VM_WRITE|PROCESS_CREATE_THREAD|PROCESS_QUERY_INFORMATION,FALSE,pid);
  if (!process) return false;
  SIZE_T bytes=(dll.size()+1)*sizeof(wchar_t);
  void* remote=VirtualAllocEx(process,nullptr,bytes,MEM_COMMIT|MEM_RESERVE,PAGE_READWRITE);
  if (!remote) {CloseHandle(process);return false;}
  SIZE_T written=0;
  bool ok=WriteProcessMemory(process,remote,dll.c_str(),bytes,&written) && written==bytes;
  HANDLE thread=nullptr;
  if (ok) {
    auto target=gsv::RemoteLoadLibraryAddress(m.remoteKernel,m.remoteKernelBase);
    if (target) thread=CreateRemoteThread(process,nullptr,0,target,remote,0,nullptr);
    ok=thread!=nullptr;
  }
  bool completed=false;
  if (thread) {
    DWORD result=WaitForSingleObject(thread,10000),code=0;
    completed=result==WAIT_OBJECT_0;
    ok=ok && completed && GetExitCodeThread(thread,&code) && code!=0;
    CloseHandle(thread);
  }
  // A hung LoadLibrary thread may still read its argument. Keep that allocation
  // until process exit rather than freeing memory under the remote thread.
  if (!thread || completed) VirtualFreeEx(process,remote,0,MEM_RELEASE);
  CloseHandle(process);return ok;
}
bool request(DWORD pid,const gsv::Request& r) {
  if (!permitted(modules(pid))) return false;
  std::wstring name=L"\\\\.\\pipe\\GSValuationV1."+std::to_wstring(pid);
  if (!WaitNamedPipeW(name.c_str(),5000)) return false;
  HANDLE pipe=CreateFileW(name.c_str(),GENERIC_READ|GENERIC_WRITE,0,nullptr,OPEN_EXISTING,FILE_FLAG_OVERLAPPED,nullptr);
  if (pipe==INVALID_HANDLE_VALUE) return false;
  bool ok=gsv::PipeWrite(pipe,&r,sizeof(r),GetTickCount64()+gsv::kPipeIoTimeoutMs);
  std::uint32_t length=0;
  if (ok) ok=gsv::PipeRead(pipe,&length,sizeof(length),GetTickCount64()+10000) &&
             length>0 && length<=gsv::kMaxResponse;
  std::string body;
  if (ok) {
    body.resize(length);
    ok=gsv::PipeRead(pipe,body.data(),length,GetTickCount64()+gsv::kPipeIoTimeoutMs);
  }
  if (ok) {
    const std::uint32_t ack=gsv::kResponseAck;
    ok=gsv::PipeWrite(pipe,&ack,sizeof(ack),GetTickCount64()+gsv::kPipeIoTimeoutMs);
  }
  CloseHandle(pipe);
  if (ok) std::cout<<body<<"\n";
  return ok;
}
void usage() { std::wcerr<<L"usage: gsv_client --hash FILE | --preflight PID | --inject PID | PID capabilities|snapshot_summary|snapshot|candidates|evaluate PLAYER [KIND [SUBJECT [KEY [PLOT]]]] | PID snapshot_page PLAYER plots|cities OFFSET COUNT\n"; }
} // namespace
int wmain(int argc,wchar_t** argv) {
  if (argc==3 && wcscmp(argv[1],L"--hash")==0) {
    std::string digest=gsv::Sha256File(argv[2]);if (digest.empty()) return 2;
    std::cout<<digest<<"\n";return 0;
  }
  DWORD pid=0;
  if (argc==3 && (wcscmp(argv[1],L"--preflight")==0 || wcscmp(argv[1],L"--inject")==0)) {
    if (!pidArgument(argv[2],pid)) {usage();return 2;}
    auto m=modules(pid);bool allowed=permitted(m);
    std::cout<<"{\"known_exact_file_identity\":"<<(allowed?"true":"false")
             <<",\"runtime_abi_verified\":false,\"gameplay_parity_verified\":false}\n";
    if (!allowed) return 3;
    if (wcscmp(argv[1],L"--preflight")==0) return 0;
    std::wstring current=gsv::ModulePath(nullptr);auto slash=current.find_last_of(L"\\/");
    if (slash==std::wstring::npos) return 2;
    std::wstring dll=current.substr(0,slash+1)+L"gsv_bridge.dll";
    if (!inject(pid,m,dll)) {std::cerr<<"DLL injection failed\n";return 4;}
    std::cout<<"{\"injection_requested\":true,\"service_verified\":false}\n";return 0;
  }
  if (argc<4 || argc>8 || !pidArgument(argv[1],pid)) {usage();return 2;}
  gsv::Request r{};r.magic=gsv::kMagic;r.version=gsv::kVersion;r.subject=-1;r.plot=-1;
  if (wcscmp(argv[2],L"capabilities")==0) r.operation=1;
  else if (wcscmp(argv[2],L"snapshot")==0) r.operation=2;
  else if (wcscmp(argv[2],L"candidates")==0) r.operation=3;
  else if (wcscmp(argv[2],L"evaluate")==0) r.operation=4;
  else if (wcscmp(argv[2],L"snapshot_summary")==0) r.operation=5;
  else if (wcscmp(argv[2],L"snapshot_page")==0) r.operation=6;
  else {usage();return 2;}
  int player=0;if (!integer(argv[3],player,0,63)) {usage();return 2;}r.player=player;
  if (r.operation==6) {
    if (argc!=7 || !ascii(argv[4],r.kind,sizeof(r.kind),false)
        || !integer(argv[5],r.subject,0,2147483647)
        || !integer(argv[6],r.plot,1,64)) return 2;
  } else {
    if (r.operation==5 && argc!=4) return 2;
    if (argc>=5 && !ascii(argv[4],r.kind,sizeof(r.kind),false)) return 2;
    if (argc>=6 && !integer(argv[5],r.subject,-1,2147483647)) return 2;
    if (argc>=7 && !ascii(argv[6],r.key,sizeof(r.key),true)) return 2;
    if (argc>=8 && !integer(argv[7],r.plot,-1,2147483647)) return 2;
  }
  if (!gsv::ValidRequest(r)) return 2;
  if (!request(pid,r)) {std::cerr<<"pipe unavailable or request failed\n";return 5;}
  return 0;
}
