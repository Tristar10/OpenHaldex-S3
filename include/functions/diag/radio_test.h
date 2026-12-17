#pragma once

#include <stdint.h>

// Parked radio test (docs/RADIO_TEST.md): finds out what bunches the cockpit's
// Wi-Fi frames by changing only this board's Bluetooth / ESP-NOW use in timed
// steps. Started by a line on USB serial, never by itself; nothing is stored,
// so any reset returns to normal. Haldex control is not touched.
//   TEST RUN   steps A1-A6, then normal (needs the app connected and the
//              cockpit link up; TEST RUN ANY skips that check)
//   TEST HOLD  Bluetooth silent (as A4) until TEST STOP, a reset or 45 min
//   TEST STOP  back to normal now
void radioTestTick();  // from loop()
// Step number while a test runs (sent as TTG1 channel 45), 0 = no test.
uint8_t radioTestStep();
