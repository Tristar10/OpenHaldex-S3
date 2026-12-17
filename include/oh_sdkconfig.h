// Force-included into every file (platformio.ini). The framework's sdkconfig.h
// defines these itself, so plain -D flags lost: until v1.1.64 the NimBLE host
// buffers were in internal RAM although platformio.ini asked for PSRAM.
// Only for settings of code compiled here, never of the prebuilt libraries.
#pragma once
#include "sdkconfig.h"

// NimBLE host buffers in PSRAM; the controller stays internal.
#undef CONFIG_BT_NIMBLE_MEM_ALLOC_MODE_INTERNAL
#undef CONFIG_BT_NIMBLE_MEM_ALLOC_MODE_EXTERNAL
#define CONFIG_BT_NIMBLE_MEM_ALLOC_MODE_EXTERNAL 1

// Pairing (LE Secure Connections, P-256) runs on the NimBLE host task; the
// default is tight when the app pairs/reconnects right after boot.
#undef CONFIG_BT_NIMBLE_HOST_TASK_STACK_SIZE
#define CONFIG_BT_NIMBLE_HOST_TASK_STACK_SIZE 6144
