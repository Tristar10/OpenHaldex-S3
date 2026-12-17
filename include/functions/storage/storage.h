#pragma once

#include <Arduino.h>
#include <ArduinoJson.h>

void storageInit();
void storageLoad();
void storageSave();

bool storageFsReady();

void storageMarkDirty();
bool storageIsDirty();
void storageClearDirty();

struct MapTable;
bool storageLoadMapPath(const String& path);
bool storageReadMapFile(const String& path, MapTable& out);
bool storageSaveMapName(const String& name, String& outPath);
bool storageDeleteMapPath(const String& path);
void storageListMaps(JsonArray out);
String storageGetCurrentMapPath();
void storageSetCurrentMapPath(const String& path);

bool storageGetWifiCreds(String& ssid, String& pass);
void storageSetWifiCreds(const String& ssid, const String& pass);
void storageClearWifiCreds();

bool storageGetWifiStaEnabled();
// Last channel the MMI hotspot was joined on (0 = unknown). Keeps ESP-NOW on
// that channel while the hotspot is away.
uint8_t storageGetWifiStaChannel();
void storageSetWifiStaChannel(uint8_t channel);
void storageSetWifiStaEnabled(bool enabled);

bool storageGetWifiApPassword(String& pass);
void storageSetWifiApPassword(const String& pass);
void storageClearWifiApPassword();
String storageGetMmiTarget();
void storageSetMmiTarget(const String& ip);  // empty clears
uint8_t storageGetMmiFastHz();               // 0 off, 50, 100
void storageSetMmiFastHz(uint8_t hz);
bool storageGetEspnowEnabled(bool fallback);  // TT-Engine link; fallback = never set
void storageSetEspnowEnabled(bool on);
