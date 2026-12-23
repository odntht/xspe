/* fault.c - a program for a console: what sys_mmapper_enable_page_fault_notification (327) takes. A PS3 of 4.92 answered
 * EINVAL to the request that the lv2 resolute made, and no source said why. What it answered to these on 2026-12-22 is
 * fault.console, and this kernel's answers are held to it (lv2_fault, lv2_fault_turns).
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Every request of a table is made, each with an area and a queue of its own: the pages' size, the area's access rights,
 * the flag 0x10000 ([RPCS3] lv2/sys_memory.h: SPU threads may cause page faults too), before or after memory is mapped
 * in the area, and three kinds of queue. Then, when one was taken, the one thing that can end the program: an access
 * where nothing is mapped, by the main thread, with another that takes the event, maps memory there and lets it go on.
 */
#include "probe.h"

LV2_PRX(void, sys_process_exit, int32_t status);

struct request {
	uint32_t page, rights, spu, mapped, queue;
};
/* (rights: any; the PPU's two; its threads alone; none said) */
static const uint32_t pages[] = { 0x400, 0x200 }, rights[] = { 0xF, 0xC, 0x8, 0 };
enum { QUEUES = 3, REQUESTS = 2 * 4 * 2 * 2 * QUEUES, TAKEN_ROWS = 14 };

/* the resolute's own; first in first out, as long as one can be, with no name; one for SPU threads */
static int64_t queue_make(uint32_t kind, uint32_t *queue)
{
	struct {
		uint32_t protocol;
		int32_t type;
		char name[8];
	} a = { .protocol = kind == 1 ? 1 : 2, .type = kind == 2 ? 2 : 1 };
	if (kind != 1)
		memcpy(a.name, "memhole", 8);
	return LV2_CALL(0, "a queue", sys_event_queue_create, lv2_ptr(queue), lv2_ptr(&a), 0, kind == 1 ? 127 : 4);
}

static struct {
	uint32_t area, queue, memory;
} now;

static int64_t memory_in(uint32_t at, uint32_t page, uint32_t *memory)
{
	int64_t r = LV2_CALL(0, "memory", sys_mmapper_allocate_shared_memory, NO_KEY, MIB, page, lv2_ptr(memory));
	return r ? r : LV2_CALL(0, "memory", sys_mmapper_map_shared_memory, at, *memory, 0x40000);
}

/* the request Q made, its area, queue and memory in NOW -> LV2's answer to 327; *BEFORE is set when another call that has
 * to go first was refused, and the answer is that one's */
static int64_t ask(const struct request *q, int *before)
{
	int64_t r;
	memset(&now, 0, sizeof now);
	*before = 1;
	r = LV2_SC(sys_mmapper_allocate_address, 0x10000000, q->page | q->rights | q->spu << 16, 0x10000000,
		   lv2_ptr(&now.area));
	if (!r && q->mapped)
		r = memory_in(now.area, q->page, &now.memory);
	if (!r)
		r = queue_make(q->queue, &now.queue);
	if (r)
		return r;
	*before = 0;
	return LV2_SC(sys_mmapper_enable_page_fault_notification, now.area, now.queue);
}

static void give_back(void)
{
	uint32_t gone = 0;
	if (now.memory) {
		LV2_CALL(0, "memory", sys_mmapper_unmap_shared_memory, now.area, lv2_ptr(&gone));
		LV2_CALL(0, "memory", sys_mmapper_free_shared_memory, now.memory);
	}
	/* an area that is watched may not go before its queue */
	if (now.area && !LV2_CALL(0, "an area", sys_mmapper_free_address, now.area))
		now.area = 0;
	if (now.queue)
		LV2_CALL(0, "a queue", sys_event_queue_destroy, now.queue, 1);
	if (now.area)
		LV2_CALL(0, "an area, its queue gone", sys_mmapper_free_address, now.area);
}

static char name[COLUMNS + 1];
static const char *request_name(const struct request *q)
{
	line_n = 0;
	add(q->page == 0x400 ? "1M" : "64K");
	add(" RIGHTS ");
	add_number(q->rights, 16, 1);
	add(q->spu ? " 10000" : " -");
	add(q->mapped ? " MAPPED" : " EMPTY");
	add(" QUEUE ");
	add_number(q->queue, 10, 1);
	strcpy(name, line);
	return name;
}

/* ---- the access ---- */

static struct request chosen;
static volatile uint32_t handled;

static void answer(const char *what, int64_t r)
{
	step_name = what;
	step_row = rows_n;
	done(r);
}

static void handler(void *arg)
{
	static struct {
		uint64_t gpr[32];
		uint32_t cr, pad;
		uint64_t xer, lr, ctr, pc;
	} context;
	struct lv2_regs e = { .r3 = now.queue, .r5 = 5000000 }; /* r4 is an address, r5 the time in microseconds */
	uint32_t at, thread, memory = 0;
	(void)arg;
	lv2_sc_regs(LV2_NR_sys_event_queue_receive, &e);
	if (e.r3) {
		answer("THE EVENT, WITHIN 5 S. THE PROGRAM ENDS HERE", (int64_t)e.r3);
		sys_process_exit(4);
	}
	at = (uint32_t)e.r5;
	thread = (uint32_t)e.r6;
	line_n = 0;
	add("KEY ");
	add_number(e.r4, 16, 16);
	add(" ADDRESS ");
	add_number(e.r5, 16, 8);
	step_row = rows_n;
	say(WHITE);
	line_n = 0;
	add("THREAD ");
	add_number(e.r6, 16, 16);
	add(" CAUSE ");
	add_number(e.r7, 16, 16);
	step_row = rows_n;
	say(WHITE);
	step("ITS REGISTERS, 58");
	done(LV2_SC(sys_ppu_thread_get_page_fault_context, thread, lv2_ptr(&context)));
	line_n = 0;
	add("PC ");
	add_number(context.pc, 16, 8);
	add(" LR ");
	add_number(context.lr, 16, 8);
	add(" R1 ");
	add_number(context.gpr[1], 16, 8);
	step_row = rows_n;
	say(WHITE);
	step("MEMORY THERE");
	done(memory_in(at & ~(MIB - 1), chosen.page, &memory));
	step("LET IT GO ON, 57");
	handled = 1;
	done(LV2_SC(sys_ppu_thread_recover_page_fault, thread));
}

static void access_(void)
{
	volatile uint32_t *hole;
	uint64_t id = 0;
	int before;
	int64_t r;
	step("THE REQUEST AGAIN, FOR THE ACCESS");
	r = ask(&chosen, &before);
	if (!r)
		r = lv2_thread_start(&id, handler, NULL, 1000, 0x10000, "handler");
	done(r);
	if (r)
		return;
	/* 32 MiB in, where no request of these has memory */
	hole = (volatile uint32_t *)(uintptr_t)(now.area + 0x02000040u);
	step("AN ACCESS WITH NO MEMORY BEHIND IT");
	*hole = 0x12345678;
	r = *hole == 0x12345678 && handled ? 0 : WRONG;
	lv2_thread_join(id);
	answer("IT WENT ON, AND THE WORD IS THERE", r);
}

void CTIL_N(main)(void)
{
	struct request q, none = { 0x400, 0xF, 0, 1, 0 };
	uint32_t n, i, taken = 0;
	int before;
	int64_t r;
	probe_begin("PAGE FAULTS, 327. GREEN: TAKEN. RED: REFUSED.");
	row_set(1, "LAST: AN ACCESS WITH NO MEMORY. IT MAY END THIS", WHITE);
	for (n = 0; n < REQUESTS; n++) {
		q.queue = n % QUEUES;
		q.mapped = !(n / QUEUES % 2); /* (the resolute's own request is the first) */
		q.spu = n / QUEUES / 2 % 2;
		q.rights = rights[n / QUEUES / 4 % 4];
		q.page = pages[n / QUEUES / 16];
		rows_n = 2 + (taken < TAKEN_ROWS ? taken : TAKEN_ROWS);
		step(request_name(&q));
		r = ask(&q, &before);
		if (before)
			strcpy(more, ", NOT ASKED:");
		done(r);
		if (!r && !taken++)
			chosen = q;
		give_back();
	}
	refused = 0;
	rows_n = 2 + (taken < TAKEN_ROWS ? taken : TAKEN_ROWS);
	/* which check comes first: a queue that is not there, an address that is no area's, the same area twice */
	step("NO SUCH QUEUE");
	ask(&none, &before);
	done(LV2_SC(sys_mmapper_enable_page_fault_notification, now.area, 0));
	step("NO SUCH AREA");
	done(LV2_SC(sys_mmapper_enable_page_fault_notification, now.area + 0x10000, now.queue));
	give_back();
	line_n = 0;
	add("TAKEN: ");
	add_number(taken, 10, 1);
	add(" OF ");
	add_number(REQUESTS, 10, 1);
	step_row = rows_n;
	say(WHITE);
	if (taken) {
		step("THE SAME AREA TWICE");
		ask(&chosen, &before);
		done(LV2_SC(sys_mmapper_enable_page_fault_notification, now.area, now.queue));
		give_back();
		/* the rows start again: the taken ones are in the log */
		for (i = 2; i < rows_n; i++)
			row_set(i, "", WHITE);
		rows_n = 2;
		access_();
	}
	probe_end();
	lv2_puts("fault: DONE\n");
	CTIL_N(host_exit_status)(0);
}
