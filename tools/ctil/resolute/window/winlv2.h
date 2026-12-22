/* winlv2.h - what winlv2.c, the window back end of a PS3, asks of the RSX; lv2rsx.c answers.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Each says which call was refused, and the answer (lv2core.h, lv2_answer).
 */
#ifndef CTIL_WINLV2_H
#define CTIL_WINLV2_H

#include <stdint.h>

/* the RSX brought up, before the video output's mode is set -> the address of its memory, *BYTES of it, or 0 said */
uint32_t lv2win_open(uint32_t *bytes);
/* flips wait for the vertical blank -> 0, or -1 said */
int lv2win_vsync(void);
/* display buffer K: W x H pixels of 32 bits, its rows PITCH bytes apart, at OFFSET in the RSX's memory -> 0, or -1 said */
int lv2win_buffer(uint32_t k, uint32_t offset, uint32_t pitch, uint32_t w, uint32_t h);
/* the flip to display buffer K asked for -> 0, or -1 said */
int lv2win_flip(uint32_t k);
/* BYTES of main memory for a picture that the RSX can read -> its address, or 0 said: the
 * processor then scales into the display buffer */
uint32_t lv2win_picture(uint32_t bytes);
/* with the next flip, before it: W x H pixels of 32 bits, their rows without a gap, at PICTURE (in lv2win_picture's
 * memory) into the rectangle X Y WIDTH HEIGHT of the buffer flipped to, each pixel the nearest one. The RSX has read
 * them when the flip is done */
void lv2win_scale(uint32_t picture, uint32_t w, uint32_t h, const uint32_t rect[4]);
/* 1 once the flip asked last is done */
int lv2win_flipped(void);

#endif
