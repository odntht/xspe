/* setstore.h - setting.h's store, and the host interfaces that read it (src/run/hosts.lisp:
 * host-setting-given, host-setting-byte). Included by the platform resolute once (unix.c, win32.c), which defines
 * the ones that set a setting (host-arg-setting, host-setting-fresh-dir, host-setting-set) with CTIL_N(setting_put).
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * A table of SETTINGS_MAX settings, index 0 none, each a name, the option that gave it and the offset of its value
 * in a pool of SETTING_POOL bytes (offset 0 none). A value set again takes new bytes of the pool: a run sets a
 * handful, once each. */
#include <string.h>
#include "setting.h"

#define SETTINGS_MAX 64u        /* the settings a run holds */
#define SETTING_NAME_MAX 40u    /* a name's bytes, its 0 included */
#define SETTING_POOL 65536u     /* the values' bytes, each one's 0 included */

static struct {
	char name[SETTING_NAME_MAX];
	uint32_t value;     /* the offset of its value in setting_pool */
	const char *option; /* the option that gave it (the command line's string), NULL when the run set it */
} setting_table[SETTINGS_MAX + 1u];
static uint32_t setting_count;
static char setting_pool[SETTING_POOL];
static uint32_t setting_pool_used = 1u;

/* the index of the setting NAME in setting_table, 0 when it has none */
static uint32_t setting_index(const char *name)
{
	uint32_t i;
	for (i = 1u; i <= setting_count; i++)
		if (!strcmp(setting_table[i].name, name))
			return i;
	return 0u;
}

const char *CTIL_N(setting)(const char *name)
{
	uint32_t i = setting_index(name);
	const char *v = i ? setting_pool + setting_table[i].value : NULL;
	return v && *v ? v : NULL;
}

const char *CTIL_N(setting_said)(const char *name)
{
	uint32_t i = setting_index(name);
	return i && setting_table[i].option ? setting_table[i].option : name;
}

/* the setting NAME is not kept, said as an error through the host's console (a freestanding host has no stdio): A, the
 * number X, B, and with C the number Y and C -> -1 */
static int32_t setting_refused(const char *name, const char *a, uint64_t x, const char *b, uint64_t y, const char *c)
{
	CTIL_N(host_console_error)(1);
	CTIL_N(host_write_host_string)(CTIL_NAME ": the setting ");
	CTIL_N(host_write_host_string)(name);
	CTIL_N(host_write_host_string)(a);
	CTIL_N(host_write_udec)(x);
	CTIL_N(host_write_host_string)(b);
	if (c) {
		CTIL_N(host_write_udec)(y);
		CTIL_N(host_write_host_string)(c);
	}
	CTIL_N(host_newline)();
	CTIL_N(host_console_error)(0);
	return -1;
}

int32_t CTIL_N(setting_put)(const char *name, const char *option, const char *value)
{
	size_t n = strlen(name), v = strlen(value);
	uint32_t i = setting_index(name);
	if (!n)
		return -1; /* a name too long: ctil_kit_name has said so */
	if (n >= SETTING_NAME_MAX)
		return setting_refused(name, ": a name of ", n, " bytes, and the store takes ", SETTING_NAME_MAX - 1u, "");
	if (!i && setting_count == SETTINGS_MAX)
		return setting_refused(name, ": the store holds ", SETTINGS_MAX, " settings, all taken", 0, NULL);
	if (v >= SETTING_POOL - setting_pool_used)
		return setting_refused(name, ": a value of ", v, " bytes, and the store has room for ",
				       SETTING_POOL - setting_pool_used - 1u, "");
	if (!i) {
		i = ++setting_count;
		memcpy(setting_table[i].name, name, n + 1u);
	}
	memcpy(setting_pool + setting_pool_used, value, v + 1u);
	setting_table[i].value = setting_pool_used;
	setting_table[i].option = option;
	setting_pool_used += (uint32_t)v + 1u;
	return 0;
}

uint8_t CTIL_N(host_setting_given)(const char *name)
{
	char kname[SETTING_NAME_MAX];
	return CTIL_N(setting)(ctil_kit_name(name, kname, sizeof kname)) != NULL;
}

int32_t CTIL_N(host_setting_byte)(const char *name, uint32_t k)
{
	char kname[SETTING_NAME_MAX];
	const char *v = CTIL_N(setting)(ctil_kit_name(name, kname, sizeof kname));
	if (v == NULL)
		return -2;
	return k < strlen(v) ? (int32_t)ctil_host_to_guest_byte((uint8_t)v[k]) : -1;
}
