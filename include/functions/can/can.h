#pragma once

#include <Arduino.h>
#include <driver/twai.h>

bool chassis_can_send(const twai_message_t& msg, TickType_t timeout_ticks);
bool haldex_can_send(const twai_message_t& msg, TickType_t timeout_ticks, bool generated = false);

bool chassis_can_receive(twai_message_t& msg);
bool haldex_can_receive(twai_message_t& msg);

void broadcastOpenHaldex(void* arg);
void parseCAN_chs(void* arg);
void parseCAN_hdx(void* arg);

void canInit();
bool canInitChassisOnly(twai_mode_t mode = TWAI_MODE_NO_ACK);
void canDeinit();
void haldexCanSleep();
void canRecoverIfBusFailure();
void canPoll();

// rpm source timing (diagnostics): every write of received_vehicle_rpm from
// CAN, timed when the CAN task processes it. canRpmDiagTake() returns the
// window since the last call and starts a new one.
struct CanRpmDiag {
  uint32_t id;          // CAN id of the last rpm frame
  uint8_t bus;          // 0 chassis, 1 Haldex
  uint32_t frames;      // rpm writes in the window
  uint32_t changes;     // writes that changed the value
  uint32_t dtMinUs, dtMaxUs, dtSumUs, dtN;
  uint32_t gaps50;      // intervals > 50 ms
  uint16_t value;
};
void canRpmDiagTake(CanRpmDiag& out);
// Raw arrival of the two engine-speed ids (0x0A8 MO_Drehzahl_01, 0x187
// MO_Drehzahl_VM) on each bus, whatever the mapping: [id][bus].
struct CanIdWatch {
  uint32_t frames;
  uint32_t dtMaxUs;
};
void canIdWatchTake(CanIdWatch out[2][2]);
