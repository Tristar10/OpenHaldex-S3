#pragma once

#include <Arduino.h>

#include <stdint.h>

// Sends live values to an Audi MMI (MIB2 head unit) over the MMI's own Wi-Fi
// hotspot, for display on the virtual cockpit. OpenHaldex joins the hotspot
// with its STA settings (app: More > Wi-Fi). In the one-board build
// (OH_ENABLE_WEB=0) there is no AP; Wi-Fi exists only for this link.
// UDP "TTG1" datagrams go to the STA gateway (the MMI); the head unit answers
// each with "TTA1". Its port is discovered in 49153-49162 (the range the stock
// firewall opens, shared with wireless CarPlay). See docs/MMI_LINK.md.
//
// No task of its own: mmiLinkTick() is called from loop() and rate-limits
// itself. With no STA connection it only checks every 500 ms; until the head
// unit answers it sends a probe every 250 ms, each to the next port in the
// range, so a home router on the STA side never gets the full 20 Hz stream.
void mmiLinkInit();
void mmiLinkTick();
// Bench only: send to this IPv4 address instead of the STA gateway. Empty
// string clears it. Returns false for an invalid address.
bool mmiLinkSetTarget(const String& ip);
// Cockpit test pattern: for `seconds` (0 = stop, max 600) the TTG1 values
// sweep through their ranges with a held launch phase, flags bit0 set. Only
// what is sent to the MMI changes; Haldex control is untouched. Channels 12,
// 22 and 23 stay real so MMI commands can still be checked.
void mmiLinkTestPattern(uint16_t seconds);
uint32_t mmiLinkTestPatternRemainingMs();
// Fast frame: between the full 25 Hz frames, a small TTG1 (flags bit1) with
// only rpm, pedal and speed, at 50 or 100 Hz (Motor_1's own rate). 0 = off.
void mmiLinkSetFastHz(uint8_t hz);
uint8_t mmiLinkGetFastHz();

struct MmiLinkStats {
  bool staConnected;
  bool linked;        // ack seen in the last 3 s
  uint32_t gateway;   // STA gateway, network order as in IPAddress
  uint32_t sent;
  uint32_t acks;
  uint32_t rttLastMs;
  uint32_t rttMaxMs;
  uint32_t huRx;      // datagrams the head unit says it received
  uint32_t huLost;    // gaps the head unit counted
  uint32_t lastAckAgeMs;
  uint16_t port;      // head unit UDP port in use / being probed
  uint32_t sendFail;  // datagrams the UDP stack refused (no buffer)
  uint32_t linkLost;  // linked -> unlinked transitions since boot
  uint32_t lastLostMs;  // millis() of the last one, 0 if none
  uint32_t fastSent;    // fast frames sent (subset of sent)
};

void mmiLinkGetStats(MmiLinkStats& out);

// Timing window (diagnostics): spacing between successful TTG1 sends and ack
// round trips (acks are now drained on every loop() call, ~10 ms). Returns
// the window since the last call and starts a new one.
struct MmiTiming {
  uint32_t sends, sendDtMinUs, sendDtMaxUs, sendDtSumUs, sendDtN;
  uint32_t rttN, rttMinUs, rttMaxUs, rttSumUs;
};
void mmiLinkTimingTake(MmiTiming& out);

// Same, for one step of the parked radio test, plus a round-trip histogram
// and the round trip by send time within the hotspot's beacon period.
constexpr uint16_t kMmiRttBinMs[] = {15, 20, 30, 40, 50, 60, 80, 120, 250, 1000};  // upper edges
constexpr size_t kMmiRttBins = sizeof(kMmiRttBinMs) / sizeof(kMmiRttBinMs[0]) + 1;  // last = above
constexpr size_t kMmiBeaconBins = 8;  // 12.8 ms each
struct MmiStepTiming {
  MmiTiming base;
  uint32_t rttHist[kMmiRttBins];
  bool tsfValid;
  uint32_t beaconN[kMmiBeaconBins];
  uint32_t beaconRttSumUs[kMmiBeaconBins];
};
void mmiLinkStepTimingStart();
void mmiLinkStepTimingTake(MmiStepTiming& out);  // and stop
uint16_t mmiLinkLastSeq();  // seq of the last TTG1 sent

// Latest head-unit stats JSON (tt-zoom "TTS1" reply), copied into `out`
// (NUL-terminated). Returns its length, 0 if none yet or it doesn't fit.
// Calling it also asks the link to query the head unit (1 Hz for 10 s).
size_t mmiLinkHeadUnitStats(char* out, size_t cap, uint32_t& age_ms);
