/*
 * cider-padtest.exe: lists the game controllers Windows programs see inside Cider, one per line:
 *   xinput <slot>                   an XInput (Xbox-style) controller in that slot
 *   dinput <name>                   a DirectInput game controller
 * Cider shows this in Settings ("Test in Windows") to tell whether games will see a controller.
 *
 * Build: x86_64-w64-mingw32-gcc -O2 -s -o cider-padtest.exe padtest.c -lxinput -ldinput8 -ldxguid -lole32
 */
#define DIRECTINPUT_VERSION 0x0800
#include <windows.h>
#include <xinput.h>
#include <dinput.h>
#include <stdio.h>

static BOOL CALLBACK on_device(LPCDIDEVICEINSTANCEW inst, LPVOID ctx) {
    char name[MAX_PATH];
    WideCharToMultiByte(CP_UTF8, 0, inst->tszProductName, -1, name, sizeof(name), NULL, NULL);
    printf("dinput %s\n", name);
    return DIENUM_CONTINUE;
}

int main(void) {
    for (DWORD i = 0; i < XUSER_MAX_COUNT; i++) {
        XINPUT_STATE st;
        if (XInputGetState(i, &st) == ERROR_SUCCESS) printf("xinput %lu\n", (unsigned long)i);
    }
    IDirectInput8W *di;
    if (SUCCEEDED(DirectInput8Create(GetModuleHandleW(NULL), DIRECTINPUT_VERSION, &IID_IDirectInput8W, (void **)&di, NULL))) {
        IDirectInput8_EnumDevices(di, DI8DEVCLASS_GAMECTRL, on_device, NULL, DIEDFL_ATTACHEDONLY);
        IDirectInput8_Release(di);
    }
    printf("done\n");
    fflush(stdout);
    return 0;
}
