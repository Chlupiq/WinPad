/* A 32-bit x86 Windows program that plays one second of a 440 Hz tone through
 * winmm's waveOut, as a game of the 2000s plays its sound: the default device
 * (mmdevapi, Madeira's audio driver underneath), 44.1 kHz 16-bit stereo, one
 * buffer, then it waits until the device has played it. It prints what each
 * call returns; exit code 0 when the buffer was played, 1 otherwise.
 * No headers: what it uses is declared here. */
typedef void* HANDLE;
typedef unsigned int UINT;
typedef unsigned long DWORD;
typedef unsigned short WORD;
typedef int BOOL;
typedef struct {
  WORD wFormatTag, nChannels;
  DWORD nSamplesPerSec, nAvgBytesPerSec;
  WORD nBlockAlign, wBitsPerSample, cbSize;
} WAVEFORMATEX;
typedef struct WAVEHDR {
  char* lpData;
  DWORD dwBufferLength, dwBytesRecorded;
  DWORD* dwUser;
  DWORD dwFlags, dwLoops;
  struct WAVEHDR* lpNext;
  DWORD* reserved;
} WAVEHDR;

#define STD_OUTPUT_HANDLE ((DWORD)-11)
#define WAVE_MAPPER ((UINT)-1)
#define WHDR_DONE 1

__declspec(dllimport) HANDLE __stdcall GetStdHandle(DWORD);
__declspec(dllimport) BOOL __stdcall WriteFile(HANDLE, const void*, DWORD, DWORD*, void*);
__declspec(dllimport) void __stdcall Sleep(DWORD);
__declspec(dllimport) __declspec(noreturn) void __stdcall ExitProcess(UINT);
__declspec(dllimport) UINT __stdcall waveOutGetNumDevs(void);
__declspec(dllimport) UINT __stdcall waveOutOpen(HANDLE*, UINT, const WAVEFORMATEX*, DWORD, DWORD, DWORD);
__declspec(dllimport) UINT __stdcall waveOutPrepareHeader(HANDLE, WAVEHDR*, UINT);
__declspec(dllimport) UINT __stdcall waveOutWrite(HANDLE, WAVEHDR*, UINT);
__declspec(dllimport) UINT __stdcall waveOutUnprepareHeader(HANDLE, WAVEHDR*, UINT);
__declspec(dllimport) UINT __stdcall waveOutClose(HANDLE);

#define RATE 44100
static short samples[RATE * 2];

static void put(const char* s) {
  DWORD n = 0, len = 0;
  while (s[len]) len++;
  WriteFile(GetStdHandle(STD_OUTPUT_HANDLE), s, len, &n, 0);
}

static void line(const char* what, UINT value) {
  char buf[16];
  int i = 15;
  buf[i] = 0;
  do buf[--i] = (char)('0' + value % 10); while ((value /= 10) && i);
  put(what);
  put(buf + i);
  put("\n");
}

void start(void) {
  /* A triangle wave at 440 Hz, about half of full scale: integers only. */
  const int period = RATE / 440;
  for (int i = 0; i < RATE; i++) {
    int p = i % period, v = p < period / 2 ? p : period - p;
    short s = (short)((v * 4 * 16000) / period - 16000);
    samples[2 * i] = samples[2 * i + 1] = s;
  }
  line("tone: waveOutGetNumDevs = ", waveOutGetNumDevs());
  WAVEFORMATEX fmt = {1, 2, RATE, RATE * 4, 4, 16, 0};
  HANDLE out = 0;
  UINT r = waveOutOpen(&out, WAVE_MAPPER, &fmt, 0, 0, 0);
  line("tone: waveOutOpen = ", r);
  if (r) ExitProcess(1);
  WAVEHDR hdr = {(char*)samples, sizeof(samples), 0, 0, 0, 0, 0, 0};
  line("tone: waveOutPrepareHeader = ", waveOutPrepareHeader(out, &hdr, sizeof(hdr)));
  line("tone: waveOutWrite = ", waveOutWrite(out, &hdr, sizeof(hdr)));
  int waited = 0;
  while (!(*(volatile DWORD*)&hdr.dwFlags & WHDR_DONE) && waited < 5000) {
    Sleep(50);
    waited += 50;
  }
  line("tone: ms until played = ", (UINT)waited);
  const BOOL played = (hdr.dwFlags & WHDR_DONE) != 0;
  waveOutUnprepareHeader(out, &hdr, sizeof(hdr));
  waveOutClose(out);
  put(played ? "tone: played\n" : "tone: the buffer was never played\n");
  ExitProcess(played ? 0 : 1);
}
