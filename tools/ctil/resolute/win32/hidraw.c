/* hidraw.c - the rawinput input back end (XSPE_INPUT_HOST=rawinput*, docs/hid.md "The rawinput back end"): the
 * abstract HID state (tools/ctil/resolute/hid) from Win32's raw input, with the win_raw window host.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Compiled in a build whose input host is rawinput, rawinput_xinput, or rawinput_xinput_dll (cmake/kit.cmake,
 * CTIL_INPUT_RAWINPUT, CTIL_INPUT_EXTERN); its window host must be win_raw (cmake/switch.cmake refuses
 * another): the WM_INPUT messages reach winwin.c's window procedure on its pump thread, which hands each
 * one here (winraw_input) [W32-RAW].
 *
 * The devices are registered for window 0 (RegisterRawInputDevices, usage page 01h: 06h the keyboard, 02h the mouse)
 * with neither RIDEV_INPUTSINK nor RIDEV_NOLEGACY: the input is the run's while one of its windows has the focus, as
 * SDL's is (INPUTSINK would take it from other programs' windows too), and the legacy messages stay, so that the
 * window menu, Alt+F4 and the mouse's place (WM_MOUSEMOVE, GetCursorPos) still work.
 *
 * When CTIL_XINPUT is defined (rawinput_xinput or rawinput_xinput_dll), gamepads in slots 0..3 are polled and
 * mapped by hidxinput.c through ctil_xinput_pump / ctil_xinput_pad / ctil_xinput_stamp. Slot 0 always connects
 * via the keyboard-as-pad table (ctil_hid_keypad), merged on top of any controller.
 *
 * The keyboard: RAWKEYBOARD's MakeCode is the set-1 make code, with RI_KEY_E0 / RI_KEY_E1 for its prefixes and
 * RI_KEY_BREAK for a release; hidset1.h (the dos back end's table, [KEYCODEMAPDB]) gives its usage, into the state
 * and queue that hidwin.h keeps (shared with hidmsg.c, the winmm back end).
 *
 * The mouse as the touch panels: its left button (panel 0) or right button (1), from RAWMOUSE's button flags; the
 * place is the cursor's in the window under it, through window.c win_point (the screen under the cursor).
 */
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include <windows.h>

#include "../hid/hid.h"
#include "../window/window.h"
#include "../dos/hidset1.h"
#include "hidwin.h"

/* the window (window/winwin.c) registers the devices and passes WM_INPUT on in a build that says one of these: without them
   this file would hear no key, and nothing would say so */
#if !defined(CTIL_INPUT_RAWINPUT) && !defined(CTIL_WINRAW_KB)
#error "hidraw.c: the build gives neither CTIL_INPUT_RAWINPUT (cmake/inputhost.cmake) nor CTIL_WINRAW_KB (cmake/kit.cmake)"
#endif

void CTIL_N(winraw_register)(HWND hwnd);
void CTIL_N(winraw_input)(HWND hwnd, LPARAM lparam, uint64_t ns);
#ifdef CTIL_XINPUT
void CTIL_N(ctil_xinput_pump)(void);
int CTIL_N(ctil_xinput_pad)(uint32_t slot, uint32_t *digital, int16_t axis[6]);
uint64_t CTIL_N(ctil_xinput_stamp)(uint32_t slot);
#endif

static int kb_e1;                               /* Pause: E1h 1Dh 45h, the 1Dh seen */

void CTIL_N(winraw_register)(HWND hwnd)
{
	RAWINPUTDEVICE d[2];
	d[0].usUsagePage = 0x01;
	d[0].usUsage = 0x06;
	d[0].dwFlags = 0;
	d[0].hwndTarget = hwnd;
	d[1] = d[0];
	d[1].usUsage = 0x02;
	if (!RegisterRawInputDevices(d, 2, sizeof d[0]))
		fprintf(stderr, "input: RegisterRawInputDevices: error %lu\n", (unsigned long)GetLastError());
}

void CTIL_N(winraw_input)(HWND hwnd, LPARAM lparam, uint64_t ns)
{
	RAWINPUT ri;
	UINT size = sizeof ri;
	(void)hwnd;
	if (GetRawInputData((HRAWINPUT)lparam, RID_INPUT, &ri, &size, sizeof ri.header) == (UINT)-1)
		return;
	if (ri.header.dwType == RIM_TYPEKEYBOARD) {
		const RAWKEYBOARD *k = &ri.data.keyboard;
		unsigned code = k->MakeCode & 0x7F;
		int down = !(k->Flags & RI_KEY_BREAK);
		if (k->Flags & RI_KEY_E1) {
			kb_e1 = code == 0x1D;
			return;
		}
		if (kb_e1) {
			kb_e1 = 0;
			if (code == 0x45)
				key(0x48, down, ns); /* Pause */
			return;
		}
		/* E0h 2Ah / AAh, Print Screen's fake shifts, have no usage in the E0h table */
		key(k->Flags & RI_KEY_E0 ? hid_set1_e0[code] : hid_set1[code], down, ns);
	} else if (ri.header.dwType == RIM_TYPEMOUSE) {
		USHORT f = ri.data.mouse.usButtonFlags;
		uint32_t b = __atomic_load_n(&buttons, __ATOMIC_RELAXED);
		if (f & RI_MOUSE_LEFT_BUTTON_DOWN)
			b |= 1;
		if (f & RI_MOUSE_LEFT_BUTTON_UP)
			b &= ~1u;
		if (f & RI_MOUSE_RIGHT_BUTTON_DOWN)
			b |= 2;
		if (f & RI_MOUSE_RIGHT_BUTTON_UP)
			b &= ~2u;
		__atomic_store_n(&buttons, b, __ATOMIC_RELEASE);
		if (f)
			__atomic_store_n(&stamp, ns, __ATOMIC_RELEASE);
	}
}

#ifdef CTIL_WINRAW_KB
/* Paired with sdl3/hidsdl.c on win_raw: hidraw.c provides WM_INPUT keyboard/mouse (hidwin.h) and
 * exports the slot-0 keypad overlay + keyboard stamp for hidsdl.c to merge with SDL3 gamepads. */
void CTIL_N(ctil_winraw_keypad)(uint32_t *digital, int16_t axis[6])
{
	ctil_hid_keypad(kb_down, digital, axis);
}

uint64_t CTIL_N(ctil_winraw_stamp)(void)
{
	return __atomic_load_n(&stamp, __ATOMIC_ACQUIRE);
}
#else
void CTIL_N(hidb_pump)(void)
{
#ifdef CTIL_XINPUT
	CTIL_N(ctil_xinput_pump)();
#endif
}

int CTIL_N(hidb_pad)(uint32_t slot, uint32_t *digital, int16_t axis[6])
{
	uint32_t d = 0;
	int i;
	int on = slot == 0;
	for (i = 0; i < 6; i++)
		axis[i] = 0;
#ifdef CTIL_XINPUT
	if (CTIL_N(ctil_xinput_pad)(slot, &d, axis) == 0)
		on = 1;
#endif
	if (slot == 0)
		ctil_hid_keypad(kb_down, &d, axis);
	*digital = d;
	return on ? 0 : -1;
}

uint64_t CTIL_N(hidb_stamp)(uint32_t slot)
{
#ifdef CTIL_XINPUT
	uint64_t p = CTIL_N(ctil_xinput_stamp)(slot);
#else
	uint64_t p = 0;
#endif
	uint64_t k = slot == 0 ? __atomic_load_n(&stamp, __ATOMIC_ACQUIRE) : 0;
	return k > p ? k : p;
}
#endif
