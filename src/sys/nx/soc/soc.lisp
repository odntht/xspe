;;;; soc.lisp - the Switch's Tegra X1 (T210) as a bus: its physical memory map, its devices, the board around them.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The machine's hardware in a build with the devices switch (the lle
;;;; mode): physical addresses ([HEKATE] bdk/soc/t210.h; the T210 TRM
;;;; "Address Map", not read here: *unverified* beyond that use):
;;;;
;;;;   4000_0000h  IRAM, 256 KiB             8000_0000h  DRAM
;;;;   5000_0000h  host1x (its first 16 KiB: the sync points)
;;;;   7C01_0000h  TZRAM, 64 KiB (the secure monitor's; [AMS]
;;;;               secmon_memory_layout.hpp MemoryRegionPhysicalTzram)
;;;;   5420_0000h  DC (display A)            5430_0000h  DSI
;;;;   5450_0000h  TSEC                      6000_4000h  LIC/ICTLR (6x 256 B)
;;;;   5434_0000h  VIC, 5438_0000h NVJPG, 5448_0000h NVDEC, 544C_0000h NVENC
;;;;               (64 KiB each, minimal Falcon host regs, UNVERIFIED live boot)
;;;;   6000_5000h  TMR                       6000_6000h  CAR (clocks and resets)
;;;;   6000_D000h  GPIO
;;;;   6002_0000h  APB DMA (its channels at +1000h, 40h each; [T210TRM]
;;;;               21.2.6, [FREEBSDDT] 6002_0000h, 1400h bytes)
;;;;   7000_0000h  APB_MISC                  7000_3000h  PINMUX
;;;;   7000_6000h  UART-A to E (+0, +40h, +200h, +300h, +400h; [T210TRM] 2.1
;;;;               Table 1)
;;;;   7000_A000h  PWM (4 channels, stride 10h; UNVERIFIED live boot)
;;;;   7000_C000h  I2C1-6 (at +0, +400h, +500h, +700h, +1000h, +1100h)
;;;;   7000_D400h  SPI1-4 (+200h each; [T210TRM] 2.1 Table 1, "SPI 2B-1" to
;;;;               "SPI 2B-4")
;;;;   7000_E000h  RTC                       7000_E400h  PMC
;;;;   7000_F800h  FUSE                      7001_2000h  SE
;;;;   7001_9000h  MC (7001_C000h, 7001_D000h its channels)
;;;;   7001_B000h  EMC (7001_E000h, 7001_F000h its channels)
;;;;   700B_0000h  SDMMC1-4 (+200h each)
;;;;   7011_0000h  DFLL (CL-DVFS)
;;;;
;;;; IRAM, TZRAM and DRAM are the core's wide space at their physical addresses
;;;; (the devices' DMA reaches them there, src/dev/dev). A device window is
;;;; reached through its device's read and write functions with the byte
;;;; offset in the window (MC's and EMC's channel windows: MC's reach the
;;;; one MC, EMC's broadcast window writes both channels and reads the
;;;; first). A device page with no block described (5000_0000h-7FFF_FFFFh)
;;;; holds what is written to it, in the wide space, its page named once
;;;; (with --log 1); any other address reads 0 and drops writes.
;;;;
;;;; The board: SDMMC1 holds the SD card, whose slot drives GPIO PZ1 low
;;;; while a card is in it; I2C1 has the BQ24193 charger (6Bh), the MAX17050
;;;; fuel gauge (36h), the TMP451 sensor (4Ch) and the BM92T36 USB-PD
;;;; controller (18h); I2C5 has the MAX77620 PMIC
;;;; (3Ch) with its RTC (68h) and the MAX77621 CPU and GPU regulators (1Bh,
;;;; 1Ch) ([HEKATE]'s bdk/power and bdk/thermal drivers address them so);
;;;; SPI4 has the LSM6DS3H six-axis sensor on its chip select 0 (the
;;;; console's six-axis sensor, CAL0's ConsoleSixAxisSensorModuleType 1
;;;; ([SWITCHBREW] "Calibration"); SPI4 and chip select 0 are those Horizon's
;;;; Bus sysmodule drives, seen in its accesses: COMMAND 4060_0007h, CS_SEL
;;;; 0). UART-D has the Bluetooth controller, the BCM4356A3 (src/dev/net/bt),
;;;; on its line, its reset BT_RST on GPIO PH4, held while PH4 is low
;;;; ([SWITCHBREW] "Bus services": UartPort 1 UART-D "Bluetooth", the GPIO
;;;; pads BtRst H4 "Bluetooth Reset", ApWakeBt H3, BtWakeAp H5; [AMS]
;;;; gpio_internal_pad_map_combination.inc and gpio_initial_config_icosa.inc:
;;;; BtRst an output, low at start). ApWakeBt, the host's wake line to the
;;;; chip, is not followed (the chip never sleeps); BtWakeAp, the chip's to
;;;; the host, stays low. UART-A, B, C and E have a debug console each:
;;;; what is sent there is said as `nx uart:` lines (Hekate and Atmosphère
;;;; print on UART-A; B and C are the Joy-Con rails, no Joy-Con attached).
;;;;
;;;; The SoC's own small blocks are baseline devices (src/dev/dev) with what
;;;; their drivers wait for:
;;;;   * TMR: TIMERUS_CNTR_1US (10h) is the machine's microseconds;
;;;;   * RTC: MILLI_SECONDS (10h) the milliseconds of the current second,
;;;;     its read latching SECONDS (08h) into SHADOW_SECONDS (0Ch);
;;;;   * CAR: a PLL's BASE register (80h ... E8h, 5A4h, 5E8h) reads LOCK (27) while its
;;;;     ENABLE (30) is set; CLK_ENB_x_SET / _CLR and RST_DEV_x_SET / _CLR
;;;;     set and clear bits of CLK_OUT_ENB_x and RST_DEVICES_x, and read as
;;;;     them: "for reads, you can use either method to retrieve the
;;;;     reset/clock-enable state of each peripheral" ([T210TRM] 5.2.100;
;;;;     the offsets from 5.2.2-5.2.7, 5.2.87-5.2.111, 5.2.114-5.2.117,
;;;;     5.2.144-5.2.151; Horizon's pcv sets a clock and reads the SET
;;;;     register back); PLLU_BASE
;;;;     (C0h) and UTMIP_PLL_CFG0 (480h) start as the boot ROM's USB leaves
;;;;     them (SOC-RESET; the maintainer chose this state at reset,
;;;;     *(unverified)*);
;;;;   * APB_MISC: GP_HIDREV (804h) is read-only and gives the chip, 21h,
;;;;     major revision 1 (the T210; 2 is the T210B01), minor revision 2
;;;;     (19:16): A02, a Switch's revision ([LINUXFUSE], [NXDMESG]; minor 0
;;;;     is no revision); PP_STRAPPING_OPT_A (008h) is read-only (0 at reset);
;;;;   * FUSE: SKU_INFO (110h) 83h, the Switch's ODIN; RESERVED_ODM4 (1D8h)
;;;;     204h, an Icosa in production; the rest 0;
;;;;   * KFUSE: STATE (80h) done, its CRC passed;
;;;;   * PMC: PWRGATE_TOGGLE (30h) with START (8) turns the power partition
;;;;     its PARTID (4:0) names on or off in PWRGATE_STATUS (38h) at once,
;;;;     START reading 0 ([AMS] fusee_cpu.cpp PowerOnPartition waits on
;;;;     both); the rest reads back what was written;
;;;;   * PINMUX: reads back what was written; LOCK (bit 7) ignores subsequent
;;;;     writes to that register until reset.
;;;; The CCPLEX's blocks (the four Cortex-A57s' side; [AMS] fusee_cpu.cpp's
;;;; SetupCpu and StartCpu, secmon_memory_layout.hpp's windows):
;;;;   * GIC (5004_1000h distributor, 5004_2000h CPU interface): src/dev/irq/gic,
;;;;     each access with the CPU (SOC-CPU) and security (SOC-NS) the bus is
;;;;     given (the BPMP's: CPU 0, secure);
;;;;   * FLOW (6000_7000h): RAM_REPAIR (40h) REQ (0) is done at once, STS
;;;;     (1) set; the rest reads back what was written;
;;;;   * SB (6000_C000h): AA64_RESET_LOW (230h, bit 0 a flag) and HIGH
;;;;     (234h) are the CPUs' reset vector (SOC-CPU-RESET-VECTOR);
;;;;   * CAR's RST_CPUG_CMPLX_SET (450h) and _CLR (454h): the CPU complex's
;;;;     resets, all held at power on: CPURESETn (n), CORERESETn (16+n),
;;;;     NONCPURESET (29); SOC-CPU-RUNNING says when core n is out of reset
;;;;     and powered (CRAIL 0, C0NC 15 and its CEn: 14, 9, 10, 11);
;;;;   * SysCtr0 (700F_0000h): the system counter at CNTFID0 (20h; fusee
;;;;     writes 19.2 MHz), counting from CNTCV0/1 (08h, 0Ch) while CNTCR
;;;;     (00h) EN (0) is set (SOC-COUNTER: the CPUs' generic timers read it).
;;;; Time passes when the machine says (SOC-ADVANCE): a frame ends on the
;;;; display every 16 667 µs (60 Hz).

(in-package :sys.nx.soc)

(defconstant +iram+ #x40000000)
(defconstant +iram-size+ #x40000)
(defconstant +dram+ #x80000000)
(defconstant +irom+ #x00100000)
(defconstant +irom-size+ #x18000)
(defconstant +irom-vec-size+ #x40)
(defconstant +tzram+ #x7C010000)
(defconstant +tzram-size+ #x10000)
(defconstant +frame-us+ 16667)
(defconstant +sd-overlay-base+ #x4000000000)   ; the SD card's write overlay in the wide space

(declaim (type (simple-array (unsigned-byte 8) (98304)) *soc-irom*)
         (type u32 *soc-irom-loaded* *soc-strap-opt-a* *usb1-rcm-entered*))
(defparameter *soc-irom* (make-array 98304 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *soc-irom-loaded* 0)
(defparameter *soc-strap-opt-a* 0)
(defparameter *usb1-rcm-entered* 0)

(declaim (type tegra-mc *mc*) (type tegra-emc *emc0* *emc1*) (type tegra-dc *dc* *dcb*) (type tegra-dsi *dsi*)
         (type tegra-se *se*) (type tegra-tsec *tsec*) (type tegra-gpio *gpio*) (type tegra-host1x *host1x*)
         (type tegra-dfll *dfll*) (type tegra-xusb *xusb*)
         (type tegra-i2c *i2c1* *i2c2* *i2c3* *i2c4* *i2c5* *i2c6*)
         (type tegra-spi *spi1* *spi2* *spi3* *spi4*)
         (type tegra-sdmmc *sdmmc1* *sdmmc2* *sdmmc3* *sdmmc4*)
         (type dev *car* *tmr* *rtc* *pmc* *misc* *pinmux* *fuse* *bpcache* *mselect*
               *sor1* *dpaux1* *soctherm* *mipi-cal* *res-sema* *arb-sema* *ipatch* *usb1* *actmon* *qspi* *flow* *sb* *sysctr*)
         (type tegra-uart *uarta* *uartb* *uartc* *uartd* *uarte*)
         (type serial-console *cona* *conb* *conc* *cone*) (type bt-hci *bt*) (type tegra-apbdma *apbdma*)
         (type gic *gic*) (type u32 *cpug-rst* *soc-cpu* *soc-ns* *soc-tzram-denied* *soc-tzdram-denied*
               *soc-pmc-reset-req* *soc-pmc-reset-src*)
         (type u32 *rtc-sec-off* *rtc-shadow-sec* *rtc-sec-alarm0* *rtc-alarm1* *rtc-ms-alarm0*
               *rtc-armed* *rtc-intr-mask* *rtc-intr-status* *soc-rtc-line*)
         (type u64 *ctr-base* *ctr-us*)
         (type u64 *soc-us* *soc-next-frame* *dram-size*) (type u32 *soc-unmapped*))
(defparameter *mc* (make-tegra-mc))
(defparameter *apbdma* (make-tegra-apbdma))
(defparameter *emc0* (make-tegra-emc))
(defparameter *emc1* (make-tegra-emc))
(defparameter *dc* (make-tegra-dc))
(defparameter *dcb* (make-tegra-dc))
(defparameter *dsi* (make-tegra-dsi))
(defparameter *se* (make-tegra-se))
(defparameter *tsec* (make-tegra-tsec))
(defparameter *host1x* (make-tegra-host1x))
(defparameter *dfll* (make-tegra-dfll))
(defparameter *xusb* (make-tegra-xusb))
(defparameter *gpio* (make-tegra-gpio))
(defparameter *i2c1* (make-tegra-i2c))
(defparameter *i2c2* (make-tegra-i2c))
(defparameter *i2c3* (make-tegra-i2c))
(defparameter *i2c4* (make-tegra-i2c))
(defparameter *i2c5* (make-tegra-i2c))
(defparameter *i2c6* (make-tegra-i2c))
(defparameter *spi1* (make-tegra-spi))
(defparameter *spi2* (make-tegra-spi))
(defparameter *spi3* (make-tegra-spi))
(defparameter *spi4* (make-tegra-spi))
(defparameter *sdmmc1* (make-tegra-sdmmc))
(defparameter *sdmmc2* (make-tegra-sdmmc))
(defparameter *sdmmc3* (make-tegra-sdmmc))
(defparameter *sdmmc4* (make-tegra-sdmmc))
(defparameter *car* (make-dev))
(defparameter *tmr* (make-dev))
(defparameter *rtc* (make-dev))
(defparameter *pmc* (make-dev))
(defparameter *misc* (make-dev))
(defparameter *pinmux* (make-dev))
(declaim (type u32 *kfuse-keyaddr* *kfuse-curaddr*)
         (type (simple-array (unsigned-byte 32) (144)) *kfuse-keys*))
(defparameter *kfuse-keyaddr* 0)
(defparameter *kfuse-curaddr* 0)
(defparameter *kfuse-keys* (make-array 144 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *fuse* (make-dev))
(defparameter *bpcache* (make-dev))     ; the BPMP's cache controller
(defparameter *mselect* (make-dev))     ; T210 MSELECT (5006_0000h..5006_0FFFh)
(defparameter *sor1* (make-dev))        ; T210 SOR1 (5458_0000h..545B_FFFFh)
(defparameter *dpaux1* (make-dev))      ; T210 DPAUX1 (545C_0000h..545F_FFFFh)
(defparameter *soctherm* (make-dev))    ; T210 SOCTHERM (700E_2000h..700E_2FFFh)
(defparameter *mipi-cal* (make-dev))    ; T210 MIPI_CAL (700E_3000h..700E_3FFFh)
(defparameter *res-sema* (make-dev))    ; T210 RES_SEMA (6000_1000h..6000_1FFFh)
(defparameter *arb-sema* (make-dev))    ; T210 ARB_SEMA (6000_2000h..6000_2FFFh)
(defparameter *ipatch* (make-dev))      ; T210 IPATCH (6001_DC00h..6001_DFFFh)
(defparameter *usb1* (make-dev))        ; T210 USB1/USBD (7D00_0000h..7D00_3FFFh)
(defparameter *actmon* (make-dev))      ; T210 ACTMON (6000_C800h..6000_CBFFh)
(defparameter *qspi* (make-dev))        ; T210 QSPI (7041_0000h..7041_0FFFh)
(defparameter *gic* (make-gic))
;; the master of an access to the APE's window (ape.lisp): 0 the CCPLEX, 1 the ADSP (sys/nx/adsp sets it)
(declaim (type u32 *ape-master*))
(defparameter *ape-master* 0)
(defparameter *flow* (make-dev))        ; the flow controller
(defparameter *sb* (make-dev))          ; the secure boot block
(defparameter *sysctr* (make-dev))      ; the system counter
(defparameter *uarta* (make-tegra-uart))
(defparameter *uartb* (make-tegra-uart))
(defparameter *uartc* (make-tegra-uart))
(defparameter *uartd* (make-tegra-uart))
(defparameter *uarte* (make-tegra-uart))
(defparameter *cona* (make-serial-console))   ; the debug consoles on UART-A, B, C, E
(defparameter *conb* (make-serial-console))
(defparameter *conc* (make-serial-console))
(defparameter *cone* (make-serial-console))
(defparameter *bt* (make-bt-hci))             ; the Bluetooth controller on UART-D
(defparameter *cpug-rst* #xFFFFFFFF)    ; RST_CPUG_CMPLX: the CPU complex's resets, 1 held
(defparameter *soc-cpu* 0)              ; the CPU of the access the bus makes (for the GIC's banks)
(defparameter *soc-ns* 0)               ; its security: 1 non-secure
(defparameter *soc-tzram-denied* 0)     ; denied NS accesses to TZRAM (UNVERIFIED live boot)
(defparameter *soc-tzdram-denied* 0)    ; denied NS accesses to TZDRAM/carveouts (UNVERIFIED live boot)
(defparameter *soc-pmc-reset-req* 0)    ; PMC_CNTRL MAIN_RST / WDT reset latch (UNVERIFIED live boot)
(defparameter *soc-pmc-reset-src* 0)    ; PMC_RST_STATUS source: 0=POR, 1=WATCHDOG, 3=SW_MAIN (UNVERIFIED live boot)
(defparameter *pmc-reboot-save* (make-array 768 :element-type '(unsigned-byte 32) :initial-element 0))
(declaim (type (simple-array (unsigned-byte 32) (768)) *pmc-reboot-save*))
(defparameter *fuse-reboot-save* (make-array +dev-words+ :element-type '(unsigned-byte 32) :initial-element 0))
(declaim (type (simple-array (unsigned-byte 32) (4096)) *fuse-reboot-save*))
;; T210 RTC alarm state (7000_E000h, UNVERIFIED live boot)
(defparameter *rtc-sec-off* 0)
(defparameter *rtc-shadow-sec* 0)
(defparameter *rtc-sec-alarm0* 0)
(defparameter *rtc-alarm1* 0)
(defparameter *rtc-ms-alarm0* 0)
(defparameter *rtc-armed* 0)
(defparameter *rtc-intr-mask* 0)
(defparameter *rtc-intr-status* 0)
(defparameter *soc-rtc-line* 0)
(defparameter *ctr-base* 0)             ; SysCtr0's count at *CTR-US*
(defparameter *ctr-us* 0)
;; the keys a TSEC keygen firmware leaves in the SE (an HLE answer, an open issue: dev/soc/tegra/tsec.lisp):
;; words 0-3 the TSEC key (slot 12), 4-7 the TSEC root key (slot 13), from --keys (soc/boot.lisp); words
;; 8-11 the secure boot key (the fuses' SBK, which the boot ROM leaves in slot 14: SOC-SBK)
(declaim (type (simple-array (unsigned-byte 32) (12)) *tsec-keys*))
(defparameter *tsec-keys* (make-array 12 :element-type '(unsigned-byte 32) :initial-element 0))
(declaim (type u64 *soc-last-read*))
(defparameter *soc-last-read* 0)        ; the last device register read (where a driver waits)
(defparameter *soc-us* 0)                 ; the machine's time in microseconds
(defparameter *soc-next-frame* +frame-us+)
(defparameter *soc-unmapped* 0)           ; accesses that reached no device
(defparameter *dram-size* #x100000000)    ; 4 GiB, the original Switch's

;; T210 TMR0..TMR9 (PTV/PCR) + SHARED_INTR_STATUS (1A0h), UNVERIFIED beyond TIMERUS_CNTR_1US (10h)
(declaim (type (simple-array (unsigned-byte 32) (10)) *tmr-ptv* *tmr-cnt*)
         (type u32 *tmr-irq* *soc-tmr-lines*))
(defparameter *tmr-ptv* (make-array 10 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *tmr-cnt* (make-array 10 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *tmr-irq* 0)
(defparameter *soc-tmr-lines* 0)

;; T210 WDT0..WDT4 (6000_5100h-6000_519Fh, stride 20h): CONFIG/STATUS/COMMAND/UNLOCK_PATTERN (UNVERIFIED live boot)
(declaim (type (simple-array (unsigned-byte 32) (5)) *wdt-cfg* *wdt-status* *wdt-unlocked*))
(defparameter *wdt-cfg* (make-array 5 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *wdt-status* (make-array 5 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *wdt-unlocked* (make-array 5 :element-type '(unsigned-byte 32) :initial-element 0))

;; T210 LIC/ICTLR (6 controllers at 6000_4000h-6000_45FFh, 256 bytes each), UNVERIFIED live boot
(declaim (type (simple-array (unsigned-byte 32) (6))
               *lic-virq-cpu* *lic-vfiq-cpu* *lic-isr* *lic-fir*
               *lic-ier* *lic-iep-class* *lic-cop-iep-class* *lic-cpu-ier* *lic-cop-ier*))
(defparameter *lic-virq-cpu* (make-array 6 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *lic-vfiq-cpu* (make-array 6 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *lic-isr* (make-array 6 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *lic-fir* (make-array 6 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *lic-ier* (make-array 6 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *lic-iep-class* (make-array 6 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *lic-cop-iep-class* (make-array 6 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *lic-cpu-ier* (make-array 6 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *lic-cop-ier* (make-array 6 :element-type '(unsigned-byte 32) :initial-element 0))

;; T210 EVP (Exception Vectors, 6000_F000h-6000_F3FFh, 256 u32 registers) + FLOW_CTLR_HALT_COP_EVENTS
;; (6000_7004h). Standard COP vector offsets (#x200..#x21C): RESET, UNDEF, SWI, PREFETCH_ABORT,
;; DATA_ABORT, RSVD, IRQ, FIQ. UNVERIFIED live boot.
(declaim (type (simple-array (unsigned-byte 32) (256)) *evp-regs*)
         (type u32 *flow-cop-halt-reg* *flow-cpu-halted* *flow-cpu-pwrgated*)
         (type (unsigned-byte 8) *flow-cop-halted*))
(defparameter *evp-regs* (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *flow-cop-halt-reg* 0)
(defparameter *flow-cop-halted* 0)
(defparameter *flow-cpu-halted* 0)
(defparameter *flow-cpu-pwrgated* 0)

;; T210 PWM controller (7000_A000h): 4 channels PWM_CSR_0..3 at stride 10h (+00h..+30h), UNVERIFIED live boot.
(declaim (type (simple-array (unsigned-byte 32) (4)) *pwm-csr*))
(defparameter *pwm-csr* (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0))

;; T210 Falcon media engines: 0=VIC (5434_0000h), 1=NVJPG (5438_0000h),
;; 2=NVDEC (5448_0000h), 3=NVENC (544C_0000h). Minimal host regs, UNVERIFIED live boot.
(declaim (type (simple-array (unsigned-byte 32) (4))
               *media-irqstat* *media-irqmask* *media-cpuctl* *media-bootvec*
               *media-dmactl* *media-mailbox0* *media-mailbox1* *media-scratch*))
(defparameter *media-irqstat* (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *media-irqmask* (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *media-cpuctl* (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *media-bootvec* (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *media-dmactl* (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *media-mailbox0* (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *media-mailbox1* (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *media-scratch* (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0))

(defconstant +port-h+ 7)
(defconstant +port-k+ 10)
(defconstant +port-x+ 23)
(defconstant +port-y+ 24)
(defconstant +port-z+ 25)

(defmacro soc-reset-devices ()
  `(progn ,@(mapcar (lambda (d) `(dev-reset ,d))
                    '(*mc* *emc0* *emc1* *dc* *dcb* *dsi* *tsec*
                      *car* *tmr* *rtc* *pmc* *misc* *pinmux* *fuse* *bpcache* *mselect*
                      *sor1* *dpaux1* *soctherm* *mipi-cal* *res-sema* *arb-sema* *ipatch* *usb1* *actmon* *qspi* *flow* *sb* *sysctr*))))

(defun soc-init-evp-defaults ()
  "initialize T210 EVP_CPU_*_VECTOR (100h..11Ch) and EVP_COP_*_VECTOR (200h..21Ch) to iROM hardware defaults 0010_0000h..0010_001Ch"
  (dotimes (i 8)
    (let ((vec (+ +irom+ (ash i 2))))
      (declare (type u32 vec))
      (setf (aref *evp-regs* (+ #x40 i)) vec
            (aref *evp-regs* (+ #x80 i)) vec)))
  nil)

(defun soc-reset-core ()
  "reset SoC devices, buses, and timers without clearing the loaded iROM image"
  (soc-reset-devices)
  (tgpio-reset *gpio*)
  (ti2c-reset *i2c1*) (ti2c-reset *i2c2*) (ti2c-reset *i2c3*)
  (ti2c-reset *i2c4*) (ti2c-reset *i2c5*) (ti2c-reset *i2c6*)
  (tmc-reset *mc*)
  (temc-reset *emc0*)
  (temc-reset *emc1*)
  (ttsec-reset *tsec*)
  (gic-reset *gic*)
  (th1x-reset *host1x*)
  (tdc-frame-syncpt-done *dc*)
  (tdc-frame-syncpt-done *dcb*)
  (tdsi-reset *dsi*)
  (tdfll-reset *dfll*)
  (txusb-reset *xusb*)
  (tgm20b-reset)
  (ape-reset)
  (setq *cpug-rst* #xFFFFFFFF *soc-cpu* 0 *soc-ns* 0 *soc-tzram-denied* 0 *soc-tzdram-denied* 0
        *soc-pmc-reset-req* 0 *soc-pmc-reset-src* 0
        *rtc-sec-off* 0 *rtc-shadow-sec* 0 *rtc-sec-alarm0* 0 *rtc-alarm1* 0 *rtc-ms-alarm0* 0
        *rtc-armed* 0 *rtc-intr-mask* 0 *rtc-intr-status* 0 *soc-rtc-line* 0
        *ctr-base* 0 *ctr-us* 0 *soc-lines* 0)
  (tsdmmc-reset *sdmmc1*) (tsdmmc-reset *sdmmc2*) (tsdmmc-reset *sdmmc3*) (tsdmmc-reset *sdmmc4*)
  (sdhci-attach *sdmmc1*) (sdhci-attach *sdmmc2*) (sdhci-attach *sdmmc3*) (sdhci-attach *sdmmc4*)
  ;; their ASID registers in the MC ([AMS] tegra_mc.hpp MC_SMMU_SDMMC1A_ASID ..)
  (setf (sdhci-client *sdmmc1*) #xA94 (sdhci-client *sdmmc2*) #xA98
        (sdhci-client *sdmmc3*) #xA9C (sdhci-client *sdmmc4*) #xAA0)
  (tse-reset *se*)
  (tspi-reset *spi1*) (tspi-reset *spi2*) (tspi-reset *spi3*) (tspi-reset *spi4*)
  (spi-attach (tspi-bus *spi4*) 0 +lsm6ds3h+)
  (tuart-reset *uarta*) (tuart-reset *uartb*) (tuart-reset *uartc*) (tuart-reset *uartd*) (tuart-reset *uarte*)
  (tapb-reset *apbdma*)
  (setq *soc-dma-lines* 0 *soc-host1x-irq* 0 *soc-mc-line* 0 *soc-emc-line* 0)
  (serial-console-clear *cona*) (serial-console-clear *conb*) (serial-console-clear *conc*)
  (serial-console-clear *cone*)
  (bt-attach *bt* +bcm4356a3+)
  (let ((b1 (ti2c-bus *i2c1*)) (b5 (ti2c-bus *i2c5*)))
    (i2c-attach b1 #x6B +bq24193+)
    (i2c-attach b1 #x36 +max17050+)
    (i2c-attach b1 #x4C +tmp451+)
    (i2c-attach b1 #x18 +bm92t36+)
    (i2c-attach b5 #x3C +max77620+)
    (i2c-attach b5 #x68 +max77620-rtc+)
    (i2c-attach b5 #x1B +max77621+)
    (i2c-attach b5 #x1C +max77621+))
  ;; the SD slot's card detect: high (pulled up) with no card
  (tgpio-drive *gpio* +port-z+ 2 1)
  ;; the pads Horizon's pinmux pulls up (58h at 7000_3230h-323Ch: PULL_UP, [HEKATE] bdk/soc/pinmux.h),
  ;; with nothing on the board driving them low: BUTTON_POWER_ON PX5, VOL_UP PX6, VOL_DOWN PX7 (active
  ;; low, [HEKATE] bdk/utils/btn.c: released) and BUTTON_SLIDE_SW PY0, which Horizon takes as an active-low
  ;; level interrupt (its INT_LVL 0): idle *(the pad's use on the Switch unverified)*
  (tgpio-drive *gpio* +port-x+ #xE0 1)
  (tgpio-drive *gpio* +port-y+ 1 1)
  ;; the BM92T36's alert, PK4 ([L4TDTS] tegra210-odin-pmic.dtsi): driven from ALERT_STATUS (active low, UNVERIFIED)
  (setq *soc-pd-alert* 2)
  (soc-pd-alert)
  (soc-bt-reset-line)
  ;; PMC GPU_RG_CNTRL (2D4h): RAIL_CLAMP set at reset, the GPU rail clamped until pcv removes it ([T210TRM]
  ;; 12.6.178, 12.4.8)
  (setf (dev-reg *pmc* #x2D4) 1)
  (setf (dev-reg *misc* #x804) (logior (ash 2 16) (ash #x21 8) (ash 1 4)))
  ;; APB_MISC PP_STRAPPING_OPT_A (008h): read-only hardware strapping value (default 0)
  (setf (dev-reg *misc* #x008) *soc-strap-opt-a*)
  ;; the fuses: FUSE_FUSECTRL starts in STATE_IDLE (4 << 16); SKU_INFO (110h) 83h, the Switch's T210 (ODIN):
  ;; Minerva checks it ([HEKATE] modules/hekate_libsys_minerva, mtc_mc_emc_regs.h SKU_ODIN)
  (setf (dev-reg *fuse* #x000) #x00040000)
  (setf (dev-reg *fuse* #x110) #x83)
  ;; RESERVED_ODM4 (1D8h): 204h, an Icosa (hardware type bit 2) in production (state bit 9), DRAM id 0;
  ;; Atmosphere's fusee decodes these and stops on an undefined type ([AMS] libexosphere fuse_api.cpp)
  (setf (dev-reg *fuse* #x1D8) #x204)
  (setq *kfuse-keyaddr* 0 *kfuse-curaddr* 0)
  (dotimes (i 144) (setf (aref *kfuse-keys* i) 0))
  ;; CAR OSC_CTRL (050h): 5000_0000h (5 << 28), 38.4 MHz Switch T210 crystal
  (setf (dev-reg *car* #x050) #x50000000)
  ;; the USB clocks the boot ROM leaves (its RCM speaks USB): PLLU_BASE (C0h) enabled, DIVP 1, DIVN 25, DIVM 2
  ;; (480 MHz from 38.4 MHz), and UTMIP_PLL_CFG0 (480h) DIVN 25 (23:16), DIVM 1 (15:8). Horizon's boot
  ;; checks these values and reboots when they differ ([AMS] boot_check_clock.cpp); that the boot ROM sets
  ;; them, and PLLU's ENABLE, are *(unverified)*
  (setf (dev-reg *car* #xC0) (logior (ash 1 30) (ash 1 16) (ash 25 8) 2)
        (dev-reg *car* #x480) (logior (ash 25 16) (ash 1 8)))
  ;; the CPU clock's registers that pcv reads, at their reset values ([T210TRM] 5.2.99, 5.2.197, 5.2.207,
  ;; 5.2.245, 5.2.246): DFLL_BASE (2F4h) DVFS_DFLL_RESET (0) asserted; PLLX_MISC_3 (518h) IDDQ (3) set;
  ;; PLLX_HW_CTRL_CFG (548h) SWCTL (0) set; CLK_SOURCE_DVFS_REF and _SOC (62Ch, 630h) D000_0000h
  (setf (dev-reg *car* #x2F4) 1 (dev-reg *car* #x518) 8 (dev-reg *car* #x548) 1
        (dev-reg *car* #x62C) #xD0000000 (dev-reg *car* #x630) #xD0000000)
  ;; SOCTHERM (700E_2000h): SENSOR_TEMP1 (088h) and SENSOR_TEMP2 (08Ch) reset to 0460_0460h (UNVERIFIED live boot)
  (setf (dev-reg *soctherm* #x088) #x04600460
        (dev-reg *soctherm* #x08C) #x04600460)
  ;; MC (7001_9000h): EMEM_CFG (050h) holds DRAM size in MiB (4096 MiB on Switch T210; UNVERIFIED live boot)
  (setf (dev-reg *mc* #x050) (ldb (byte 32 0) (ash *dram-size* -20)))
  ;; QSPI (7041_0000h): COMMAND1 (000h), TRANS_STATUS (010h), FIFO_STATUS (014h) reset defaults (UNVERIFIED live boot)
  (setf (dev-reg *qspi* #x000) #x43C00000
        (dev-reg *qspi* #x010) #x00FF0000
        (dev-reg *qspi* #x014) #x00400005)
  (setf *soc-us* 0 *soc-next-frame* +frame-us+ *soc-unmapped* 0 *soc-last-unmapped* 0
        *tmr-irq* 0 *soc-tmr-lines* 0 *usb1-rcm-entered* 0)
  (dotimes (i 10) (setf (aref *tmr-ptv* i) 0 (aref *tmr-cnt* i) 0))
  (dotimes (i 5) (setf (aref *wdt-cfg* i) 0 (aref *wdt-status* i) 0 (aref *wdt-unlocked* i) 0))
  (dotimes (i 6)
    (setf (aref *lic-virq-cpu* i) 0 (aref *lic-vfiq-cpu* i) 0
          (aref *lic-isr* i) 0 (aref *lic-fir* i) 0 (aref *lic-ier* i) 0
          (aref *lic-iep-class* i) 0 (aref *lic-cop-iep-class* i) 0
          (aref *lic-cpu-ier* i) 0 (aref *lic-cop-ier* i) 0))
  (dotimes (i 256) (setf (aref *evp-regs* i) 0))
  (when (= *soc-irom-loaded* 1) (soc-init-evp-defaults))
  (setq *flow-cop-halt-reg* 0 *flow-cop-halted* 0
        *flow-cpu-halted* 0 *flow-cpu-pwrgated* 0)
  (dotimes (i 4)
    (setf (aref *pwm-csr* i) 0
          (aref *media-irqstat* i) 0 (aref *media-irqmask* i) 0
          (aref *media-cpuctl* i) 0 (aref *media-bootvec* i) 0
          (aref *media-dmactl* i) 0 (aref *media-mailbox0* i) 0
          (aref *media-mailbox1* i) 0 (aref *media-scratch* i) 0))
  (dotimes (i 6144) (setf (aref *soc-pages-said* i) 0))
  nil)

(defun soc-reset ()
  "the SoC and the board as the boot ROM leaves them for a payload: devices at reset, the board's chips on
   their buses, the time at 0"
  (setq *soc-irom-loaded* 0)
  (soc-reset-core)
  ;; clear loaded iROM image on coldboot reset
  (dotimes (i +irom-size+) (setf (aref *soc-irom* i) 0))
  nil)

(defun soc-insert-sd (path len)
  "the SD card's backing image (raw or Android sparse): the host file named by the LEN bytes at flat PATH,
   its writes held in an overlay for the run -> 1, 0 when it cannot be opened"
  (declare (type u32 path len))
  (let ((r (sd-insert (sdhci-card *sdmmc1*) path len)))
    (when (= r 1)
      (tgpio-drive *gpio* +port-z+ 2 0)
      ;; the card's writes: an overlay in the wide space, sparse, for the run (src/dev/storage/sdcard)
      (sd-set-overlay (sdhci-card *sdmmc1*) +sd-overlay-base+))
    r))

(defun soc-share-emmc (sector)
  "the eMMC on SDMMC4: the SD card's image from SECTOR, laid out as an emuMMC (src/dev/storage/sdcard), its blocks and
   writes the card's -> 1, 0 when the card has no image there"
  (declare (type u64 sector))
  (sd-mmc-share (sdhci-card *sdmmc4*) (sdhci-card *sdmmc1*) sector))

(defun soc-insert-emmc (path len)
  "the eMMC on SDMMC4: the host file named by the LEN bytes at flat PATH (BOOT0, BOOT1, the user area); no write
   overlay (the wide space holds one card's): its writes refused -> 1, 0 when it cannot be opened"
  (declare (type u32 path len))
  (sd-mmc-insert (sdhci-card *sdmmc4*) path len))

;; The devices' interrupt lines on the GIC's shared ones (SPI n is interrupt 32 + n): SDMMC1-4 14, 15,
;; 19, 31, the DC 73, GPIO banks A-H 32-35, 55, 87, 89, 125, I2C1-6 38, 84, 92, 120, 53, 63
;; ([FREEBSDDT] tegra210.dtsi); SPI1-4 59, 82, 83, 93 ([T210TRM] 3.2, Tables 8 and 9); the SE 58
;; ([AMS] secmon_setup.cpp, SecurityEngineInterruptId 90); UART-A to D 36, 37, 46, 90 ([T210TRM] 3.2 Tables 7-9,
;; [FREEBSDDT]; UART-E has no line in either: none is wired). Told to the GIC when they change, each
;; microsecond of the machine's time.
(declaim (type u32 *soc-lines*))
(defparameter *soc-lines* 0)

;; the APB DMA's 32 channel lines at SPI 104 + n ([FREEBSDDT] tegra210.dtsi, apbdma's interrupts), told to the
;; GIC and LIC when they change
(declaim (type u32 *soc-dma-lines*))
(defparameter *soc-dma-lines* 0)

;; T210 HOST1X_SYNCPT_CPU0 IRQ: SPI 65 (GIC IRQ 32 + 65 = 97, UNVERIFIED live boot)
(declaim (type u8 *soc-host1x-irq*))
(defparameter *soc-host1x-irq* 0)

(defmacro soc-line (bit spi level)
  `(let ((l (if (/= 0 ,level) 1 0)))
     (unless (= l (ldb (byte 1 ,bit) *soc-lines*))
       (setq *soc-lines* (logxor *soc-lines* ,(ash 1 bit)))
       (gic-spi *gic* ,(+ 32 spi) l)
       (lic-set-irq ,spi l))))

(declaim (type u32 *soc-pd-alert*))
(defparameter *soc-pd-alert* 1)

(defun soc-pd-alert ()
  "the BM92T36's ALERT pad (PK4): low while its ALERT_STATUS (02h) has a bit set *(active low: unverified; usb
   reads the pad and, while it is low, ALERT_STATUS)*"
  (let* ((b1 (ti2c-bus *i2c1*)) (i (i2c-find b1 #x18))
         (v (if (or (= i #xFF) (= (i2c-reg16 b1 i #x02) 0)) 1 0)))
    (unless (= v *soc-pd-alert*)
      (setq *soc-pd-alert* v)
      (tgpio-drive *gpio* +port-k+ #x10 v)))
  nil)

(defun lic-sync-idx (idx)
  (declare (type u32 idx))
  (let ((pending (logior (aref *lic-isr* idx) (aref *lic-fir* idx)))
        (cpu-ier (aref *lic-cpu-ier* idx))
        (cpu-cls (aref *lic-iep-class* idx)))
    (declare (type u32 pending cpu-ier cpu-cls))
    (setf (aref *lic-virq-cpu* idx) (logand pending cpu-ier (wrap 32 (lognot cpu-cls)))
          (aref *lic-vfiq-cpu* idx) (logand pending cpu-ier cpu-cls)))
  nil)

(defun lic-set-irq (irq level)
  "set or clear T210 LIC/ICTLR ISR bit for IRQ (0..191) (UNVERIFIED live boot)"
  (declare (type u32 irq level))
  (when (< irq 192)
    (let* ((idx (ash irq -5))
           (bit (ash 1 (logand irq 31)))
           (old (aref *lic-isr* idx))
           (new (if (/= level 0)
                    (logior old bit)
                    (logand old (wrap 32 (lognot bit))))))
      (declare (type u32 idx bit old new))
      (setf (aref *lic-isr* idx) new)
      (lic-sync-idx idx)))
  nil)

(defun lic-cop-irq-pending-p ()
  "1 if any T210 LIC/ICTLR controller has a pending VIRQ_COP, else 0 (UNVERIFIED live boot)"
  (let ((any 0))
    (declare (type u32 any))
    (dotimes (i 6)
      (when (/= (logand (logior (aref *lic-isr* i) (aref *lic-fir* i))
                        (aref *lic-cop-ier* i)
                        (wrap 32 (lognot (aref *lic-cop-iep-class* i))))
                0)
        (setq any 1)))
    any))

(defun lic-cop-fiq-pending-p ()
  "1 if any T210 LIC/ICTLR controller has a pending VFIQ_COP, else 0 (UNVERIFIED live boot)"
  (let ((any 0))
    (declare (type u32 any))
    (dotimes (i 6)
      (when (/= (logand (logior (aref *lic-isr* i) (aref *lic-fir* i))
                        (aref *lic-cop-ier* i)
                        (aref *lic-cop-iep-class* i))
                0)
        (setq any 1)))
    any))

(defun lic-read (off)
  "read a T210 LIC/ICTLR register at byte offset OFF within 6000_4000h-6000_45FFh (UNVERIFIED live boot)"
  (declare (type u32 off))
  (let ((idx (ash off -8))
        (reg (logand off #xFF)))
    (declare (type u32 idx reg))
    (if (>= idx 6)
        0
        (let ((pending (logior (aref *lic-isr* idx) (aref *lic-fir* idx))))
          (declare (type u32 pending))
          (cond ((= reg #x00) (logand pending (aref *lic-cpu-ier* idx) (wrap 32 (lognot (aref *lic-iep-class* idx)))))
                ((= reg #x04) (logand pending (aref *lic-cop-ier* idx) (wrap 32 (lognot (aref *lic-cop-iep-class* idx)))))
                ((= reg #x08) (logand pending (aref *lic-cpu-ier* idx) (aref *lic-iep-class* idx)))
                ((= reg #x0C) (logand pending (aref *lic-cop-ier* idx) (aref *lic-cop-iep-class* idx)))
                ((= reg #x10) pending)
                ((= reg #x14) (aref *lic-fir* idx))
                ((= reg #x20) (aref *lic-cpu-ier* idx))
                ((= reg #x2C) (aref *lic-iep-class* idx))
                ((= reg #x30) (aref *lic-cop-ier* idx))
                ((= reg #x3C) (aref *lic-cop-iep-class* idx))
                (t 0))))))

(defun lic-write (off v mask)
  "write a T210 LIC/ICTLR register at byte offset OFF within 6000_4000h-6000_45FFh (UNVERIFIED live boot)"
  (declare (type u32 off v mask))
  (let ((idx (ash off -8))
        (reg (logand off #xFF))
        (bits (logand v mask)))
    (declare (type u32 idx reg bits))
    (when (< idx 6)
      (cond ((= reg #x18) (setf (aref *lic-fir* idx) (logior (aref *lic-fir* idx) bits)))
            ((= reg #x1C) (setf (aref *lic-fir* idx) (logand (aref *lic-fir* idx) (wrap 32 (lognot bits)))))
            ((= reg #x24) (setf (aref *lic-cpu-ier* idx) (logior (aref *lic-cpu-ier* idx) bits)))
            ((= reg #x28) (setf (aref *lic-cpu-ier* idx) (logand (aref *lic-cpu-ier* idx) (wrap 32 (lognot bits)))))
            ((= reg #x2C) (setf (aref *lic-iep-class* idx) (dev-merge (aref *lic-iep-class* idx) v mask)))
            ((= reg #x34) (setf (aref *lic-cop-ier* idx) (logior (aref *lic-cop-ier* idx) bits)))
            ((= reg #x38) (setf (aref *lic-cop-ier* idx) (logand (aref *lic-cop-ier* idx) (wrap 32 (lognot bits)))))
            ((= reg #x3C) (setf (aref *lic-cop-iep-class* idx) (dev-merge (aref *lic-cop-iep-class* idx) v mask))))
      (lic-sync-idx idx)))
  nil)

(defun tmr-irq-num (i)
  "T210 TMR index 0..9 (TMR1..TMR9, TMR0) -> LIC IRQ / GIC SPI number (UNVERIFIED live boot)"
  (declare (type u32 i))
  (cond ((= i 0) 0)
        ((= i 1) 1)
        ((= i 2) 41)
        ((= i 3) 42)
        ((= i 4) 121)
        ((= i 5) 122)
        ((= i 6) 123)
        ((= i 7) 124)
        ((= i 8) 125)
        (t 156)))

(defun soc-sync-tmr-irqs ()
  "reflect *tmr-irq* bits 0..9 into T210 LIC/ICTLR and GIC SPIs (UNVERIFIED live boot)"
  (let ((v *tmr-irq*))
    (declare (type u32 v))
    (unless (= v *soc-tmr-lines*)
      (dotimes (i 10)
        (let ((l (ldb (byte 1 i) v)))
          (declare (type u32 l))
          (unless (= l (ldb (byte 1 i) *soc-tmr-lines*))
            (let ((irq (tmr-irq-num i)))
              (declare (type u32 irq))
              (lic-set-irq irq l)
              (gic-spi *gic* (+ 32 irq) l)))))
      (setq *soc-tmr-lines* v)))
  nil)

(declaim (type u32 *soc-mc-line* *soc-emc-line*))
(defparameter *soc-mc-line* 0)
(defparameter *soc-emc-line* 0)

(defun soc-dma-lines ()
  "reflect APB DMA channel interrupts (SPI 104..135) to both GIC and T210 LIC/ICTLR (UNVERIFIED live boot)"
  (let ((v (dev-irq *apbdma*)))
    (unless (= v *soc-dma-lines*)
      (dotimes (ch 32)
        (let ((l (ldb (byte 1 ch) v)))
          (declare (type u32 l))
          (unless (= l (ldb (byte 1 ch) *soc-dma-lines*))
            (lic-set-irq (+ 104 ch) l)
            (gic-spi *gic* (+ 32 104 ch) l))))
      (setq *soc-dma-lines* v))
    nil))

(defun soc-irqs ()
  (soc-pd-alert)
  (soc-line 0 14 (dev-irq *sdmmc1*))
  (soc-line 1 15 (dev-irq *sdmmc2*))
  (soc-line 2 19 (dev-irq *sdmmc3*))
  (soc-line 3 31 (dev-irq *sdmmc4*))
  (soc-line 4 58 (dev-irq *se*))
  (soc-line 5 73 (dev-irq *dc*))
  (let ((g (dev-irq *gpio*)))
    (soc-line 6 32 (logand g 1)) (soc-line 7 33 (logand g 2)) (soc-line 8 34 (logand g 4))
    (soc-line 9 35 (logand g 8)) (soc-line 10 55 (logand g 16)) (soc-line 11 87 (logand g 32))
    (soc-line 12 89 (logand g 64)) (soc-line 13 125 (logand g 128)))
  (soc-line 14 38 (dev-irq *i2c1*))
  (soc-line 15 84 (dev-irq *i2c2*))
  (soc-line 16 92 (dev-irq *i2c3*))
  (soc-line 17 120 (dev-irq *i2c4*))
  (soc-line 18 53 (dev-irq *i2c5*))
  (soc-line 19 63 (dev-irq *i2c6*))
  (soc-line 20 59 (dev-irq *spi1*))
  (soc-line 21 82 (dev-irq *spi2*))
  (soc-line 22 83 (dev-irq *spi3*))
  (soc-line 23 93 (dev-irq *spi4*))
  (soc-line 24 36 (dev-irq *uarta*))
  (soc-line 25 37 (dev-irq *uartb*))
  (soc-line 26 46 (dev-irq *uartc*))
  (soc-line 27 90 (dev-irq *uartd*))
  (let ((l (if (/= (dev-irq *host1x*) 0) 1 0)))
    (unless (= l *soc-host1x-irq*)
      (setq *soc-host1x-irq* l)
      (gic-spi *gic* (+ 32 65) l)))
  (soc-dma-lines)
  (soc-sync-tmr-irqs)
  (rtc-check-alarm)
  ;; MC (T210 SPI 77 = GIC IRQ 109, LIC bank 2 bit 13) and EMC0/EMC1 (SPI 78 = IRQ 110, LIC bank 2 bit 14; UNVERIFIED)
  (let ((mc (dev-irq *mc*)))
    (declare (type u32 mc))
    (unless (= mc *soc-mc-line*)
      (setq *soc-mc-line* mc)
      (lic-set-irq 77 mc)
      (gic-spi *gic* (+ 32 77) mc)))
  (let ((emc (if (/= (logior (dev-irq *emc0*) (dev-irq *emc1*)) 0) 1 0)))
    (declare (type u32 emc))
    (unless (= emc *soc-emc-line*)
      (setq *soc-emc-line* emc)
      (lic-set-irq 78 emc)
      (gic-spi *gic* (+ 32 78) emc)))
  nil)

(defun soc-dc-frame (dc)
  "advance one display controller by one frame: drain queued syncpts and fire CONT_SYNCPT_VSYNC"
  (declare (type tegra-dc dc))
  (tdc-frame dc)
  ;; the GENERAL increments that wait for this frame's end or the next one's start (FRAME_DONE, FRAME_START)
  (when (/= (ldb (byte 2 5) (dev-reg dc (* 4 #x32))) 0)
    (dotimes (k (tdc-spt-n dc)) (th1x-incr *host1x* (tdc-frame-syncpt dc k)))
    (tdc-frame-syncpt-done dc))
  ;; the frame's sync point: DC_CMD_CONT_SYNCPT_VSYNC (28h) ENABLE (8), its index (7:0), while the display runs
  (let ((v (dev-reg dc (* 4 #x28))))
    (when (and (logbitp 8 v) (/= (ldb (byte 2 5) (dev-reg dc (* 4 #x32))) 0))
      (th1x-incr *host1x* (ldb (byte 8 0) v))))
  nil)

(defun soc-advance (us)
  "US microseconds pass: the display's frames that end in them; the devices' lines to the GIC"
  (declare (type u64 us))
  (soc-serial-tick us)
  (tmr-tick us)
  (soc-irqs)
  (setq *soc-us* (+ *soc-us* us))
  (rtc-check-alarm)
  (loop while (>= *soc-us* *soc-next-frame*) do
    (soc-dc-frame *dc*)
    (soc-dc-frame *dcb*)
    (setq *soc-next-frame* (+ *soc-next-frame* +frame-us+)))
  nil)

;;; ---- the small blocks ------------------------------------------------------------------------

(defun car-read (off)
  "a PLL's BASE with its LOCK while it is enabled; a SET or CLR register reads as the register it acts on"
  (declare (type u32 off))
  (if (or (= off #x340) (= off #x344) (= off #x450) (= off #x454))
      *cpug-rst*
      (let* ((sc (car-set-clr off))
             (v (dev-read *car* (if (= sc #xFFFF) off (ldb (byte 16 0) sc)))))
        (cond ((and (or (= off #x80) (= off #x90) (= off #xA0) (= off #xB0) (= off #xC0) (= off #xD0) (= off #xE0) (= off #xE8)
                        (= off #x4B8) (= off #x4E8) (= off #x4FC) (= off #x590) (= off #x5A4) (= off #x5E8) (= off #x67C))
                    (logbitp 30 v))
               (logior v (ash 1 27)))
              ;; PLLE_MISC (ECh) bit 11 is PLLE_LOCK when PLLE_BASE (E8h) is enabled ([T210TRM] 5.2.35)
              ((and (= off #xEC) (logtest (dev-read *car* #xE8) #xC0000000))
               (logior v (ash 1 11)))
              (t v)))))

(defun car-set-clr (off)
  "the register a SET or CLR register at OFF acts on, and 1 for SET, 0 for CLR; #xFFFF when OFF is neither"
  (declare (type u32 off))
  (cond ((= off #x300) #x10004) ((= off #x304) #x0004) ((= off #x308) #x10008) ((= off #x30C) #x0008)
        ((= off #x310) #x1000C) ((= off #x314) #x000C) ((= off #x320) #x10010) ((= off #x324) #x0010)
        ((= off #x328) #x10014) ((= off #x32C) #x0014) ((= off #x330) #x10018) ((= off #x334) #x0018)
        ((= off #x430) #x10358) ((= off #x434) #x0358) ((= off #x438) #x1035C) ((= off #x43C) #x035C)
        ((= off #x440) #x10360) ((= off #x444) #x0360) ((= off #x448) #x10364) ((= off #x44C) #x0364)
        ((= off #x470) #x1004C) ((= off #x474) #x004C)
        ((= off #x284) #x10280) ((= off #x288) #x0280) ((= off #x290) #x1028C) ((= off #x294) #x028C)
        ((= off #x29C) #x10298) ((= off #x2A0) #x0298) ((= off #x2A8) #x102A4) ((= off #x2AC) #x02A4)
        (t #xFFFF)))

(defun car-write (off v mask)
  (declare (type u32 off v mask))
  (let ((sc (car-set-clr off)))
    (when (and (or (= off #x004) (= off #x010) (and (/= sc #xFFFF) (or (= (ldb (byte 16 0) sc) #x004) (= (ldb (byte 16 0) sc) #x010))))
               (logbitp 15 (logand v mask)))
      (say 1 "tmp: car " (hex off 3) " := " (hex v 8) " (bit 15 SDMMC4) at " (udec *soc-us*) " us"))
    (cond ((= off #x058)
           (let ((w (dev-merge (dev-reg *car* #x058) v mask)))
             (if (logbitp 31 w)
                 (let ((win (logand w #xF)))
                   (setf (dev-reg *car* #x05C) (logand (ash (* 38400000 (+ win 1)) -15) #xFFFF)
                         (dev-reg *car* #x058) (logand w #x7FFFFFFF)))
                 (setf (dev-reg *car* #x058) w))))
          ((= off #x05C) nil)
          ((or (= off #x340) (= off #x450))
           (setq *cpug-rst* (logior *cpug-rst* (logand v mask))))
          ((or (= off #x344) (= off #x454))
           (let ((was (logior (soc-cpu-running 0) (ash (soc-cpu-running 1) 1) (ash (soc-cpu-running 2) 2)
                              (ash (soc-cpu-running 3) 3))))
             (setq *cpug-rst* (logand *cpug-rst* (wrap 32 (lognot (logand v mask)))))
             (dotimes (n 4)
               (when (and (= (soc-cpu-running n) 1) (not (logbitp n was)))
                 (say 1 "nx soc: CCPLEX core " (udec n) " out of reset at " (hex (soc-cpu-reset-vector) 10))))))
          ((= sc #xFFFF)
           (dev-store *car* off v mask))
          ((logbitp 16 sc) (dev-set-bits *car* (ldb (byte 16 0) sc) (logand v mask)))
          (t (dev-clear-bits *car* (ldb (byte 16 0) sc) (logand v mask)))))
  nil)

;;; ---- the CCPLEX's blocks ------------------------------------------------------------------------

;; The PMC's scratch registers and their locks ([HEKATE] pmc_t210.h, [AMS] tegra_pmc.hpp: the offsets; [AMS]
;; libexosphere pmc_api.cpp, DisableRegisterIndex: the locks). SECURE_SCRATCHn has two sticky bits, no more writes and
;; one above it no more reads: n 0 to 7 in SEC_DISABLE (004h) from bit 4, n 8 to 119 sixteen to a register in
;; SEC_DISABLE2 to 8. The plain SCRATCH registers have none. SEC_DISABLE's bits 0 to 3 and 23 to 31 lock what is not known here.
(defun pmc-secure-scratch-idx (off)
  "n of SECURE_SCRATCHn at PMC offset OFF, 0 to 119, or 255"
  (declare (type u32 off))
  (cond ((/= (logand off 3) 0) 255)
        ((and (>= off #xB0) (<= off #xC4)) (ash (- off #xB0) -2))
        ((and (>= off #x224) (<= off #x228)) (+ 6 (ash (- off #x224) -2)))
        ((and (>= off #x300) (<= off #x41C)) (+ 8 (ash (- off #x300) -2)))
        ((and (>= off #xA98) (<= off #xB34)) (+ 80 (ash (- off #xA98) -2)))
        (t 255)))

(defun pmc-sec-disable-reg (idx)
  "the offset of the SEC_DISABLE register that holds SECURE_SCRATCH IDX's lock bits"
  (declare (type u32 idx))
  (if (< idx 8)
      #x004
      (case (ash (- idx 8) -4) (0 #x2C4) (1 #x2D8) (2 #x5B0) (3 #x5B4) (4 #x5B8) (5 #x5BC) (t #x5C0))))

(defun pmc-sec-disable-p (off)
  "true if OFF is one of SEC_DISABLE, SEC_DISABLE2 to 8 (a bit set stays set until the reset)"
  (declare (type u32 off))
  (or (= off #x004) (= off #x2C4) (= off #x2D8) (and (>= off #x5B0) (<= off #x5C0))))

(defun pmc-scratch-lock-bit (off read)
  "1 if the secure scratch register at OFF is locked against writes (READ 0) or reads (READ 1)"
  (declare (type u32 off read))
  (let ((idx (pmc-secure-scratch-idx off)))
    (declare (type u32 idx))
    (if (= idx 255)
        0
        (ldb (byte 1 (+ read (if (< idx 8) (+ 4 (* 2 idx)) (* 2 (logand (- idx 8) 15)))))
             (dev-reg *pmc* (pmc-sec-disable-reg idx))))))

(defun pmc-scratch-locked-p (off) (declare (type u32 off)) (= (pmc-scratch-lock-bit off 0) 1))
(defun pmc-scratch-read-locked-p (off) (declare (type u32 off)) (= (pmc-scratch-lock-bit off 1) 1))

(defun pmc-read (off)
  (declare (type u32 off))
  (cond ((or (= off #x30) (= off #x34)) (logand (dev-read *pmc* off) (lognot #x100)))
        ((pmc-scratch-read-locked-p off) 0)
        (t (dev-read *pmc* off))))

(defun pmc-reboot-preserve-p (off)
  "true if the register at PMC offset OFF is a scratch register, which a reset of the machine keeps: SCRATCH0-23, 24-42,
   43-55, 56-299 and the secure ones ([HEKATE] pmc_t210.h, [AMS] tegra_pmc.hpp)"
  (declare (type u32 off))
  (or (and (>= off #x50) (<= off #xAC)) (and (>= off #xFC) (<= off #x144)) (and (>= off #x22C) (<= off #x25C))
      (and (>= off #x600) (<= off #x9CC)) (/= (pmc-secure-scratch-idx off) 255)))

(defun soc-pmc-reboot ()
  "perform a T210 PMC main/watchdog reset: reset SoC peripherals while preserving
   PMC_SCRATCH* / PMC_SECURE_SCRATCH*, loaded fuses, and loaded iROM, set PMC_RST_STATUS (1B4h)
   from *SOC-PMC-RESET-SRC* (defaulting to 3 SW_MAIN; 1 WATCHDOG), and clear reset latches
   (UNVERIFIED live boot)"
  (let ((src (if (= *soc-pmc-reset-src* 0) 3 *soc-pmc-reset-src*)))
    (declare (type u32 src))
    (dotimes (i 768)
      (let ((off (ash i 2)))
        (setf (aref *pmc-reboot-save* i)
              (if (pmc-reboot-preserve-p off) (dev-reg *pmc* off) 0))))
    (dotimes (i +dev-words+)
      (setf (aref *fuse-reboot-save* i) (aref (dev-regs *fuse*) i)))
    (soc-reset-core)
    (dotimes (i +dev-words+)
      (setf (aref (dev-regs *fuse*) i) (aref *fuse-reboot-save* i)))
    (setf (dev-reg *fuse* #x000) #x00040000)
    (dotimes (i 768)
      (let ((off (ash i 2)))
        (when (pmc-reboot-preserve-p off)
          (setf (dev-reg *pmc* off) (aref *pmc-reboot-save* i)))))
    (setf (dev-reg *pmc* #x1B4) src)
    (setq *soc-pmc-reset-req* 0
          *soc-pmc-reset-src* 0)
    nil))

(defun misc-write (off v mask)
  "APB_MISC write: GP_HIDREV (804h) and PP_STRAPPING_OPT_A (008h) are read-only."
  (declare (type u32 off v mask))
  (unless (or (= off #x804) (= off #x008))
    (dev-store *misc* off v mask))
  nil)

(defun pinmux-write (off v mask)
  "PINMUX_AUX write: LOCK (bit 7) is sticky-1; writes are ignored once locked until reset."
  (declare (type u32 off v mask))
  (unless (logbitp 7 (dev-reg *pinmux* off))
    (dev-store *pinmux* off v mask))
  nil)

(defun pmc-write (off v mask)
  (declare (type u32 off v mask))
  (cond
    ;; PMC_CLAMP_STATUS (2Ch), PMC_PWRGATE_STATUS (38h), and IO_DPD{,2}_STATUS (1BCh, 1C4h) are RO.
    ((or (= off #x2C) (= off #x38) (= off #x1BC) (= off #x1C4)) nil)
    ;; PMC_SEC_DISABLE (04h) and SEC_DISABLE2..8: sticky-1 bits (cannot clear until reset).
    ((pmc-sec-disable-p off)
     (setf (dev-reg *pmc* off) (logior (dev-reg *pmc* off) (logand v mask))))
    ;; Locked scratch registers ignore writes while their SEC_DISABLE write-lock bit is set.
    ((pmc-scratch-locked-p off) nil)
    (t
     (dev-store *pmc* off v mask)
     (when (and (= off #x00) (logbitp 4 (dev-reg *pmc* off)))
       (setq *soc-pmc-reset-req* 1
             *soc-pmc-reset-src* 3))
     (when (and (= off #x30) (logbitp 8 (dev-reg *pmc* off)))
       (let* ((partid (ldb (byte 5 0) (dev-reg *pmc* off)))
              (b (ash 1 partid))
              (next (logxor (dev-reg *pmc* #x38) b)))
         (declare (type u32 partid b next))
         (setf (dev-reg *pmc* #x38) next)
         (when (= (logand next b) 0)
           (dev-set-bits *pmc* #x2C b))
         (dev-clear-bits *pmc* off #x100)))
     (when (= off #x34)
       (dev-clear-bits *pmc* #x2C (dev-reg *pmc* off))
       (setf (dev-reg *pmc* off) 0))
     (when (or (= off #x1B8) (= off #x1C0))
       (let* ((req (dev-reg *pmc* off))
              (code (ash req -30))
              (pads (logand req #x3FFFFFFF))
              (st (if (= off #x1B8) #x1BC #x1C4)))
         (declare (type u32 req code pads st))
         (cond ((= code 1) (dev-clear-bits *pmc* st pads))
               ((= code 2) (dev-set-bits *pmc* st pads)))
         (setf (dev-reg *pmc* off) pads)))))
  nil)

(defun tmr-index (off)
  "timer index 0..9 for T210 TMR PTV/PCR offset OFF, or 10 if none (UNVERIFIED)"
  (declare (type u32 off))
  (let ((w (logand off #xFFFC)))
    (cond ((< w #x10) (ash w -3))
          ((and (>= w #x50) (< w #x90)) (+ 2 (ash (- w #x50) -3)))
          (t 10))))

(defun wdt-tmr-src-index (src)
  "map T210 WDT_CFG.TMR_SRC (0..15) to *tmr-ptv* index (0..9), or 10 if none (UNVERIFIED live boot)"
  (declare (type u32 src))
  (cond ((= src 0) 9)
        ((<= src 9) (- src 1))
        (t 10)))

(defun wdt-tmr-expired (tmr-idx)
  "advance enabled T210 WDT0..4 sourced from timer TMR-IDX on timer expiry (UNVERIFIED live boot)"
  (declare (type u32 tmr-idx))
  (dotimes (i 5)
    (let ((st (aref *wdt-status* i)))
      (declare (type u32 st))
      (when (logbitp 0 st)
        (let ((cfg (aref *wdt-cfg* i)))
          (declare (type u32 cfg))
          (when (= (wdt-tmr-src-index (ldb (byte 4 0) cfg)) tmr-idx)
            (let ((cnt (ldb (byte 8 4) st))
                  (exp (ldb (byte 2 12) st))
                  (flags (logand st #xC001)))
              (declare (type u32 cnt exp flags))
              (if (> cnt 1)
                  (setf (aref *wdt-status* i)
                        (logior flags (ash exp 12) (ash (- cnt 1) 4)))
                  (let* ((raw-per (ldb (byte 8 4) cfg))
                         (per (if (= raw-per 0) 1 raw-per)))
                    (declare (type u32 raw-per per))
                    (cond ((= exp 0)
                           (setq exp 1)
                           (when (logbitp 12 cfg)
                             (setq flags (logior flags (ash 1 14)))))
                          ((= exp 1)
                           (setq exp 2)
                           (when (logbitp 13 cfg)
                             (setq flags (logior flags (ash 1 15)))))
                          ((= exp 2)
                           (setq exp 3))
                          (t
                           (setq exp 3)
                           (when (or (logbitp 14 cfg) (logbitp 15 cfg))
                             (setq *soc-pmc-reset-req* 1
                                   *soc-pmc-reset-src* 1))))
                    (setf (aref *wdt-status* i)
                          (logior flags (ash exp 12) (ash per 4)))))))))))
  nil)

(defun tmr-tick (us)
  "advance enabled TMR0..TMR9 countdowns by US microseconds (ptv + 1 period per alula/tegra_slopemu, UNVERIFIED)"
  (declare (type u64 us))
  (let ((step (if (> us #x1FFFFFFF) #x1FFFFFFF (ldb (byte 29 0) us))))
    (declare (type u32 step))
    (dotimes (i 10)
      (let ((ptv (aref *tmr-ptv* i)))
        (declare (type u32 ptv))
        (when (logbitp 31 ptv)
          (let ((cnt (aref *tmr-cnt* i))
                (reload (ldb (byte 29 0) ptv)))
            (declare (type u32 cnt reload))
            (if (>= cnt step)
                (setf (aref *tmr-cnt* i) (- cnt step))
                (progn
                  (setq *tmr-irq* (logior *tmr-irq* (ash 1 i)))
                  (if (logbitp 30 ptv)
                      (let* ((rem (- step cnt 1))
                             (period (+ reload 1))
                             (fires (min 1024 (+ 1 (floor rem period)))))
                        (declare (type u32 rem period fires))
                        (setf (aref *tmr-cnt* i) (- reload (mod rem period)))
                        (dotimes (k fires)
                          (declare (ignore k))
                          (wdt-tmr-expired i)))
                      (progn
                        (setf (aref *tmr-ptv* i) (logand ptv #x7FFFFFFF)
                              (aref *tmr-cnt* i) 0)
                        (wdt-tmr-expired i))))))))))
  (soc-sync-tmr-irqs)
  nil)

(defun wdt-read (off)
  "read T210 WDT0..WDT4 register at TMR offset OFF (#x100..#x19F, stride #x20; UNVERIFIED live boot)"
  (declare (type u32 off))
  (let ((idx (ash (- off #x100) -5))
        (reg (logand off #x1F)))
    (declare (type u32 idx reg))
    (cond ((= reg #x00) (aref *wdt-cfg* idx))
          ((= reg #x04) (aref *wdt-status* idx))
          ((or (= reg #x08) (= reg #x0C)) 0)
          (t (dev-read *tmr* off)))))

(defun wdt-write (off v mask)
  "write T210 WDT0..WDT4 register at TMR offset OFF (#x100..#x19F, stride #x20; UNVERIFIED live boot)"
  (declare (type u32 off v mask))
  (let ((idx (ash (- off #x100) -5))
        (reg (logand off #x1F))
        (bits (logand v mask)))
    (declare (type u32 idx reg bits))
    (cond ((= reg #x00)
           (setf (aref *wdt-cfg* idx) (dev-merge (aref *wdt-cfg* idx) v mask)))
          ((= reg #x04) nil)
          ((= reg #x08)
           (when (logbitp 0 bits)
             (let* ((raw-per (ldb (byte 8 4) (aref *wdt-cfg* idx)))
                    (per (if (= raw-per 0) 1 raw-per)))
               (declare (type u32 raw-per per))
               (setf (aref *wdt-status* idx) (logior 1 (ash per 4)))))
           (when (and (logbitp 1 bits) (/= (aref *wdt-unlocked* idx) 0))
             (setf (aref *wdt-status* idx) 0
                   (aref *wdt-unlocked* idx) 0)))
          ((= reg #x0C)
           (setf (aref *wdt-unlocked* idx) (if (= bits #xC45A) 1 0)))
          (t (dev-store *tmr* off v mask))))
  nil)

(defun tmr-read (off)
  (declare (type u32 off))
  (cond ((= off #x10) (wrap 32 *soc-us*))
        ((and (>= off #x100) (< off #x1A0)) (wdt-read off))
        ((= off #x1A0) *tmr-irq*)
        (t (let ((i (tmr-index off)))
             (declare (type u32 i))
             (cond ((>= i 10) (dev-read *tmr* off))
                   ((= (logand off 4) 0) (aref *tmr-ptv* i))
                   (t (logior (if (logbitp i *tmr-irq*) (ash 1 30) 0)
                              (aref *tmr-cnt* i))))))))

(defun tmr-write (off v mask)
  (declare (type u32 off v mask))
  (cond ((or (= off #x10) (= off #x1A0)) nil)
        ((and (>= off #x100) (< off #x1A0)) (wdt-write off v mask))
        (t (let ((i (tmr-index off)))
             (declare (type u32 i))
             (cond ((>= i 10) (dev-store *tmr* off v mask))
                   ((= (logand off 4) 0)
                    (let ((n (dev-merge (aref *tmr-ptv* i) v mask)))
                      (setf (aref *tmr-ptv* i) n
                            (aref *tmr-cnt* i) (ldb (byte 29 0) n))))
                   (t
                    (when (logbitp 30 (logand v mask))
                      (setq *tmr-irq* (logand *tmr-irq* (wrap 32 (lognot (ash 1 i)))))
                      (soc-sync-tmr-irqs)))))))
  nil)

(defun evp-read (off)
  (declare (type u32 off))
  (aref *evp-regs* (logand (ash off -2) #xFF)))

(defun evp-write (off v mask)
  (declare (type u32 off v mask))
  (let ((idx (logand (ash off -2) #xFF)))
    (setf (aref *evp-regs* idx) (dev-merge (aref *evp-regs* idx) v mask)))
  nil)

(defun evp-cop-vector (kind)
  "read T210 EVP_COP_*_VECTOR (kind 0..7 -> 6000_F200h + kind*4, UNVERIFIED live boot)"
  (declare (type u32 kind))
  (aref *evp-regs* (+ #x80 (logand kind 7))))

(defun flow-cop-halted-p ()
  "1 when FLOW_CTLR_HALT_COP_EVENTS mode bits (31:29) hold the BPMP halted, else 0"
  *flow-cop-halted*)

(defun flow-cop-wake ()
  "clear FLOW_CTLR COP halt latch when an event or IRQ wakes the BPMP"
  (setq *flow-cop-halted* 0)
  nil)

(defun flow-cpu-halt-off (n)
  "byte offset of FLOW_CTLR_HALT_CPU<N>_EVENTS (00h, 14h, 1Ch, 24h)"
  (declare (type u32 n))
  (if (= n 0) #x00 (+ #x0C (* n 8))))

(defun flow-cpu-csr-off (n)
  "byte offset of FLOW_CTLR_CPU<N>_CSR (08h, 18h, 20h, 28h)"
  (declare (type u32 n))
  (if (= n 0) #x08 (+ #x10 (* n 8))))

(defun flow-cpu-halted-p (n)
  "1 when FLOW_CTLR holds CCPLEX core N halted, else 0"
  (declare (type u32 n))
  (ldb (byte 1 n) *flow-cpu-halted*))

(defun flow-read (off)
  "read a T210 FLOW_CTLR register at byte offset OFF within 6000_7000h-6000_7FFFh"
  (declare (type u32 off))
  (dev-read *flow* off))

(defun flow-write (off v mask)
  (declare (type u32 off v mask))
  (let ((csr-n (case off (#x08 0) (#x18 1) (#x20 2) (#x28 3) (t 4))))
    (declare (type u32 csr-n))
    (if (< csr-n 4)
        ;; CPU<n>_CSR: bits 14 (EVENT_FLAG) and 15 (INTR_FLAG) are W1C; retain other R/W bits.
        (let* ((cur (dev-reg *flow* off))
               (w1c (logand #xC000 v mask))
               (rw-mask (logand mask (lognot #xC000)))
               (nv (logior (logand cur (lognot rw-mask) (lognot w1c))
                           (logand v rw-mask))))
          (setf (dev-reg *flow* off) nv))
        (progn
          (dev-store *flow* off v mask)
          (when (and (= off #x40) (logbitp 0 (dev-reg *flow* off)))
            (dev-set-bits *flow* off 2))
          (when (= off #x04)
            (let ((nv (dev-reg *flow* off)))
              (setq *flow-cop-halt-reg* nv
                    *flow-cop-halted* (if (/= (ash nv -29) 0) 1 0))))
          (let ((halt-n (case off (#x00 0) (#x14 1) (#x1C 2) (#x24 3) (t 4))))
            (declare (type u32 halt-n))
            (when (< halt-n 4)
              (let ((mode (ash (dev-reg *flow* off) -29))
                    (bit (ash 1 halt-n)))
                (if (= mode 0)
                    (setq *flow-cpu-halted* (logand *flow-cpu-halted* (lognot bit)))
                    (setq *flow-cpu-halted* (logior *flow-cpu-halted* bit)))))))))
  nil)

(defun flow-cpu-sync (n irq fiq event wait-state)
  "sync FLOW_CTLR halt/powergate state for core N (0-3) with pending IRQ/FIQ/EVENT/WAIT-STATE;
   returns 1 if core N just woke from powergate, else 0"
  (declare (type u32 n irq fiq event wait-state))
  (let* ((halt-off (flow-cpu-halt-off n))
         (csr-off (flow-cpu-csr-off n))
         (ce (case n (0 14) (1 9) (2 10) (t 11)))
         (bit (ash 1 n))
         (csr (dev-reg *flow* csr-off))
         (woken 0))
    ;; WFI/WFE powergate entry when CPU<n>_CSR.ENABLE (bit 0) is set
    (when (and (/= wait-state 0)
               (not (logbitp n *flow-cpu-pwrgated*))
               (logbitp 0 csr)
               (let ((wfi-bmp (ldb (byte 4 8) csr)))
                 (or (= wfi-bmp 0) (logbitp n wfi-bmp))))
      (setq *flow-cpu-pwrgated* (logior *flow-cpu-pwrgated* bit)
            *flow-cpu-halted* (logior *flow-cpu-halted* bit))
      (dev-clear-bits *pmc* #x38 (ash 1 ce)))
    ;; Wakeup when halted or powergated
    (when (or (logbitp n *flow-cpu-halted*) (logbitp n *flow-cpu-pwrgated*))
      (let* ((halt-reg (dev-reg *flow* halt-off))
             (mode (ash halt-reg -29))
             (pwrgated (logbitp n *flow-cpu-pwrgated*))
             (irq-wake (and (/= irq 0)
                            (or (logbitp 10 halt-reg) (= mode 4) (= mode 5) (= mode 6) pwrgated)))
             (fiq-wake (and (/= fiq 0)
                            (or (logbitp 11 halt-reg) (= mode 4) (= mode 5) (= mode 6) pwrgated)))
             (evt-wake (and (/= event 0)
                            (or (logbitp 1 csr) (= mode 2) (= mode 3) (= mode 6)))))
        (when (or irq-wake fiq-wake evt-wake)
          (when (or irq-wake fiq-wake)
            (dev-set-bits *flow* csr-off #x8000))
          (when evt-wake
            (dev-set-bits *flow* csr-off #x4000))
          (setq *flow-cpu-halted* (logand *flow-cpu-halted* (lognot bit)))
          (when (/= mode 0)
            (dev-clear-bits *flow* halt-off #xE0000000))
          (when pwrgated
            (dev-set-bits *pmc* #x38 (ash 1 ce))
            (setq *flow-cpu-pwrgated* (logand *flow-cpu-pwrgated* (lognot bit))
                  woken 1)))))
    woken))

;; The UARTs (dev/soc/tegra/uart.lisp) and what is on their lines: the debug consoles, said a line at a time, and
;; the Bluetooth controller, answered at each access and each tick.
(defmacro soc-console (con u)
  `(when (> (serial-dev-n (tuart-link ,u)) 0)
     (loop while (= (serial-console-take ,con (tuart-link ,u)) 1) do
       (say 0 "nx uart: " (text (scon-line ,con) (scon-len ,con)))
       (serial-console-clear ,con))))

(defun soc-serial ()
  "the lines moved: each UART's bytes to its device, the devices' answers back"
  (when (> (serial-dev-n (tuart-link *uartd*)) 0)
    (bt-service *bt* (tuart-link *uartd*))
    (tuart-pump *uartd*))
  (soc-console *cona* *uarta*)
  (soc-console *conb* *uartb*)
  (soc-console *conc* *uartc*)
  (soc-console *cone* *uarte*)
  nil)

(defun soc-serial-tick (us)
  (declare (type u64 us))
  (bt-tick *bt* (tuart-link *uartd*) us)
  (tuart-tick *uarta* us) (tuart-tick *uartb* us) (tuart-tick *uartc* us) (tuart-tick *uartd* us)
  (tuart-tick *uarte* us)
  (soc-serial)
  (soc-apbdma-run)
  nil)

;; The APB DMA's requests (CSR's REQ_SEL, [T210TRM] 21.2.6.1): the UARTs' A 8, B 9, C 10, D 19 (uart.lisp's
;; TUART-TX-DREQ and TUART-RX-DREQ); no other device's request is modelled: a channel that waits on one never
;; moves (said once)
(defmacro soc-dreq-uart (u to-dev) `(if ,to-dev (tuart-tx-dreq ,u) (tuart-rx-dreq ,u)))

(defun soc-apbdma-dreq (req to-dev)
  (declare (type u32 req))
  (cond ((= req 8) (soc-dreq-uart *uarta* to-dev))
        ((= req 9) (soc-dreq-uart *uartb* to-dev))
        ((= req 10) (soc-dreq-uart *uartc* to-dev))
        ((= req 19) (soc-dreq-uart *uartd* to-dev))
        (t (dev-refuse *apbdma* 4 "nx soc: an APB DMA request other than the UARTs' is not modelled: request "
                       (udec req) " never comes")
           nil)))

(defun soc-apbdma-run ()
  "the APB DMA's active channels move what their requests let them: memory (through the SMMU, the MC's client
   PPCS, MC_SMMU_PPCS_ASID 270h, [AMS] tegra_mc.hpp) to the APB register, or back; then the lines move"
  (let ((act (tapb-active *apbdma*)))
    (unless (= act 0)
      (dotimes (ch 32)
        (when (logbitp ch act)
          (let ((to-dev (tapb-to-device-p *apbdma* ch)) (flow (tapb-flow-p *apbdma* ch))
                (req (tapb-req *apbdma* ch)) (apb (tapb-apb *apbdma* ch)) (guard 0))
            (declare (type u32 guard))
            (loop while (and (logbitp 31 (dev-reg *apbdma* (+ #x1000 (* ch #x40)))) (> (tapb-left *apbdma* ch) 0)
                             (< guard 8192) (or (not flow) (soc-apbdma-dreq req to-dev)))
                  do (let* ((n (min (tapb-unit *apbdma* ch) (tapb-left *apbdma* ch)))
                            (pa (tmc-translate-checked *mc* #x270 (tapb-ahb *apbdma* ch)
                                                       (if to-dev +tmc-dir-read+ +tmc-dir-write+))))
                       ;; UNVERIFIED: Linux's Tegra APBDMA driver has no channel fault/error state;
                       ;; on an SMMU fault drop the faulting write (read 0 for to-dev) and advance
                       ;; the transfer normally so the channel finishes and raises ISE_EOC.
                       (if to-dev
                           (let ((v 0))
                             (declare (type u32 v))
                             (unless (= pa +tmc-fault+)
                               (dotimes (i n) (setq v (logior v (ash (dev-dma-read8 (+ pa i)) (* 8 i))))))
                             (soc-write32 apb v #xFFFFFFFF))
                           (let ((v (soc-read32 apb)))
                             (unless (= pa +tmc-fault+)
                               (dotimes (i n) (dev-dma-write8 (+ pa i) (ldb (byte 8 (* 8 i)) v))))))
                       (tapb-moved *apbdma* ch n)
                       (setq guard (+ guard 1)))))))
      (soc-serial))
    nil))

(defun soc-bt-reset-line ()
  "BT_RST (PH4) as the GPIO block leaves it (port H's IN register, 13Ch): low holds the controller in reset"
  (bt-hold *bt* (tuart-link *uartd*) (if (logbitp 4 (tgpio-read *gpio* #x13C)) 0 1))
  (tuart-pump *uartd*)
  (soc-serial))

(defun pwm-read (o)
  "read T210 PWM controller register at offset O (7000_A000h-7000_A0FFh): PWM_CSR_0..3 at 00h/10h/20h/30h"
  (declare (type u32 o))
  (if (and (< o #x40) (= (logand o #xF) 0))
      (aref *pwm-csr* (ash o -4))
      0))

(defun pwm-write (o v mask)
  "write T210 PWM controller register at offset O (7000_A000h-7000_A0FFh): PWM_CSR_0..3 at 00h/10h/20h/30h"
  (declare (type u32 o v mask))
  (when (and (< o #x40) (= (logand o #xF) 0))
    (let ((ch (ash o -4)))
      (setf (aref *pwm-csr* ch) (dev-merge (aref *pwm-csr* ch) v mask))))
  nil)

(defun soc-uart-read (o)
  "UART-A (+0, 64 bytes), B (+40h, 64 bytes), C, D and E (+200h, +300h, +400h, 256 bytes each) ([T210TRM] 2.1)"
  (declare (type u32 o))
  (let ((r (cond ((< o #x40) (tuart-read *uarta* o))
                 ((< o #x80) (tuart-read *uartb* (- o #x40)))
                 ((< o #x200) (soc-unmapped (+ #x70006000 o)) 0)
                 ((< o #x300) (tuart-read *uartc* (- o #x200)))
                 ((< o #x400) (tuart-read *uartd* (- o #x300)))
                 (t (tuart-read *uarte* (- o #x400))))))
    (soc-serial)
    r))

(defun soc-uart-write (o v mask)
  (declare (type u32 o v mask))
  (cond ((< o #x40) (tuart-write *uarta* o v mask))
        ((< o #x80) (tuart-write *uartb* (- o #x40) v mask))
        ((< o #x200) (soc-unmapped (+ #x70006000 o)))
        ((< o #x300) (tuart-write *uartc* (- o #x200) v mask))
        ((< o #x400) (tuart-write *uartd* (- o #x300) v mask))
        (t (tuart-write *uarte* (- o #x400) v mask)))
  (soc-serial)
  nil)

(defun sb-write (off v mask)
  "write a T210 SB register at OFF (0..FFFh, SB base at +200h; UNVERIFIED live boot)"
  (declare (type u32 off v mask))
  (cond ((= off #x200)
         ;; SB_CSR (6000_C200h): bit 4 PIROM_DISABLE and bit 1 NS_RST_VEC_WR_DIS are sticky-1
         (let* ((old (dev-reg *sb* #x200))
                (new (dev-merge old v mask))
                (sticky (logand old #x12)))
           (declare (type u32 old new sticky))
           (setf (dev-reg *sb* #x200) (logior new sticky))))
        ((or (= off #x230) (= off #x234) (= off #x300))
         ;; SB_AA64_RESET_LOW/HIGH (230h/234h) and SB_CPU_RESET_VECTOR (300h):
         ;; block non-secure writes when SB_CSR.NS_RST_VEC_WR_DIS (bit 1) is set.
         (unless (and (/= *soc-ns* 0) (logbitp 1 (dev-reg *sb* #x200)))
           (dev-store *sb* off v mask)))
        (t (dev-store *sb* off v mask)))
  nil)

(defun soc-cpu-reset-vector ()
  "the CPUs' AArch64 reset vector as SB_AA64_RESET_LOW and _HIGH hold it"
  (logior (ash (dev-reg *sb* #x234) 32) (logand (dev-reg *sb* #x230) (lognot 3))))

(defun soc-cpu-running (n)
  "1 when core N (0-3) of the CCPLEX is out of reset, powered, and not halted by FLOW_CTLR:
   CPURESETn, CORERESETn and NONCPURESET clear; the partitions CRAIL, C0NC and the core's CEn on"
  (declare (type u32 n))
  (let ((ce (cond ((= n 0) 14) ((= n 1) 9) ((= n 2) 10) (t 11)))
        (pg (dev-reg *pmc* #x38)))
    (if (and (not (logbitp n *cpug-rst*)) (not (logbitp (+ 16 n) *cpug-rst*)) (not (logbitp 29 *cpug-rst*))
             (not (logbitp n *flow-cpu-halted*))
             (logbitp 0 pg) (logbitp 15 pg) (logbitp ce pg))
        1 0)))

(defun ctr-ticks (us)
  "the 19.2 MHz counts in US microseconds"
  (declare (type u64 us))
  (floor (* us 96) 5))

(defun soc-counter ()
  "SysCtr0's count now: the CPUs' generic counter"
  (if (logbitp 0 (dev-reg *sysctr* 0))
      (wrap 64 (+ *ctr-base* (- (ctr-ticks *soc-us*) (ctr-ticks *ctr-us*))))
      *ctr-base*))

(defun sysctr-read (off)
  (declare (type u32 off))
  (cond ((= off #x08) (ldb (byte 32 0) (soc-counter)))
        ((= off #x0C) (ldb (byte 32 32) (soc-counter)))
        (t (dev-read *sysctr* off))))

(defun sysctr1-read (off)
  "T210 SYSCTR1 (7010_0000h..7010_0FFFh): read-only view of the system counter (UNVERIFIED live boot)"
  (declare (type u32 off))
  (cond ((= off #x00) (ldb (byte 32 0) (soc-counter)))
        ((= off #x04) (ldb (byte 32 32) (soc-counter)))
        (t 0)))

(defun sysctr-write (off v mask)
  (declare (type u32 off v mask))
  (unless (= off #x04)
    (let ((now (soc-counter)))
      (cond ((= off #x08) (setq *ctr-base* (logior (logand now (ash #xFFFFFFFF 32)) (dev-merge (ldb (byte 32 0) now) v mask))))
            ((= off #x0C) (setq *ctr-base* (logior (ash (dev-merge (ldb (byte 32 32) now) v mask) 32) (ldb (byte 32 0) now))))
            (t (setq *ctr-base* now) (dev-store *sysctr* off v mask)))
      (setq *ctr-us* *soc-us*)))
  nil)

(defun rtc-seconds ()
  "current T210 RTC seconds from *soc-us* + *rtc-sec-off* (UNVERIFIED live boot)"
  (wrap 32 (+ (wrap 32 (floor *soc-us* 1000000)) *rtc-sec-off*)))

(defun rtc-sync-irq ()
  "reflect RTC pending & masked alarm bits (SEC_ALARM0/1, MSEC_ALARM0) into LIC bank 0 bit 2 and GIC SPI 2 (IRQ 34) (UNVERIFIED live boot)"
  (let ((l (if (/= (logand (logand *rtc-intr-status* *rtc-intr-mask*) #x7) 0)
               1 0)))
    (declare (type u32 l))
    (unless (= l *soc-rtc-line*)
      (setq *soc-rtc-line* l)
      (lic-set-irq 2 l)
      (gic-spi *gic* (+ 32 2) l)))
  nil)

(defun rtc-check-alarm ()
  "latch RTC alarm pending bits (bit 0 SEC_ALARM0, bit 1 SEC_ALARM1, bit 2 MSEC_ALARM0) on one-shot match (UNVERIFIED live boot)"
  (let ((sec (rtc-seconds))
        (ms (wrap 32 (floor *soc-us* 1000))))
    (declare (type u32 sec ms))
    (when (and (/= (logand *rtc-armed* 1) 0)
               (/= *rtc-sec-alarm0* 0) (>= sec *rtc-sec-alarm0*))
      (setq *rtc-armed* (logand *rtc-armed* (lognot 1))
            *rtc-intr-status* (logior *rtc-intr-status* 1)))
    (when (and (/= (logand *rtc-armed* 2) 0)
               (/= *rtc-alarm1* 0) (>= sec *rtc-alarm1*))
      (setq *rtc-armed* (logand *rtc-armed* (lognot 2))
            *rtc-intr-status* (logior *rtc-intr-status* 2)))
    (when (and (/= (logand *rtc-armed* 4) 0)
               (/= *rtc-ms-alarm0* 0) (>= ms *rtc-ms-alarm0*))
      (setq *rtc-armed* (logand *rtc-armed* (lognot 4))
            *rtc-intr-status* (logior *rtc-intr-status* 4))))
  (rtc-sync-irq)
  nil)

(defun rtc-read (off)
  (declare (type u32 off))
  (let ((ms (floor *soc-us* 1000)))
    (cond ((= off #x00) (dev-read *rtc* #x00)) ; APBDEV_RTC_CONTROL_0
          ((= off #x04) 0) ; APBDEV_RTC_BUSY_0: always ready (0), RO
          ((= off #x08) (rtc-seconds)) ; APBDEV_RTC_SECONDS_0
          ((= off #x0C) *rtc-shadow-sec*) ; APBDEV_RTC_SHADOW_SECONDS_0
          ((= off #x10) (setq *rtc-shadow-sec* (rtc-seconds)) (mod ms 1000)) ; APBDEV_RTC_MILLI_SECONDS_0
          ((= off #x14) *rtc-sec-alarm0*)
          ((= off #x18) *rtc-alarm1*)
          ((= off #x1C) *rtc-ms-alarm0*)
          ((= off #x28) *rtc-intr-mask*)
          ((= off #x2C) *rtc-intr-status*)
          (t (dev-read *rtc* off)))))

(defun rtc-write (off v mask)
  (declare (type u32 off v mask))
  (cond ((= off #x00) (dev-store *rtc* #x00 v mask)) ; APBDEV_RTC_CONTROL_0
        ((= off #x04) nil) ; APBDEV_RTC_BUSY_0 is RO
        ((= off #x08)
         (let ((cur (wrap 32 (floor *soc-us* 1000000)))
               (want (dev-merge (rtc-seconds) v mask)))
           (setq *rtc-sec-off* (wrap 32 (- want cur))))
         (rtc-check-alarm))
        ((= off #x0C) nil) ; APBDEV_RTC_SHADOW_SECONDS_0 is RO
        ((= off #x10) nil) ; APBDEV_RTC_MILLI_SECONDS_0 is RO
        ((= off #x14)
         (setq *rtc-sec-alarm0* (dev-merge *rtc-sec-alarm0* v mask))
         (setq *rtc-armed* (if (/= *rtc-sec-alarm0* 0)
                               (logior *rtc-armed* 1)
                               (logand *rtc-armed* (lognot 1))))
         (rtc-check-alarm))
        ((= off #x18)
         (setq *rtc-alarm1* (dev-merge *rtc-alarm1* v mask))
         (setq *rtc-armed* (if (/= *rtc-alarm1* 0)
                               (logior *rtc-armed* 2)
                               (logand *rtc-armed* (lognot 2))))
         (rtc-check-alarm))
        ((= off #x1C)
         (setq *rtc-ms-alarm0* (dev-merge *rtc-ms-alarm0* v mask))
         (setq *rtc-armed* (if (/= *rtc-ms-alarm0* 0)
                               (logior *rtc-armed* 4)
                               (logand *rtc-armed* (lognot 4))))
         (rtc-check-alarm))
        ((= off #x28)
         (setq *rtc-intr-mask* (dev-merge *rtc-intr-mask* v mask))
         (rtc-check-alarm))
        ((= off #x2C)
         (setq *rtc-intr-status* (logand *rtc-intr-status* (wrap 32 (lognot (logand v mask)))))
         (rtc-sync-irq))
        (t (dev-store *rtc* off v mask)))
  nil)

;;; ---- FUSE (7000_F800h) and KFUSE (7000_FC00h) ------------------------------------------------

(defun fuse-locked-p ()
  "true when FUSE_DISABLEREGPROGRAM (02Ch bit 0) or FUSE_WRITE_ACCESS_SW (030h bit 0) locks writes"
  (or (logbitp 0 (dev-reg *fuse* #x02C))
      (logbitp 0 (dev-reg *fuse* #x030))))

(defun fuse-read (off)
  "read a T210 FUSE register at OFF (0..3FFh; UNVERIFIED live boot)"
  (declare (type u32 off))
  (cond ((and (>= off #x1A4) (<= off #x1B4) (logbitp 0 (dev-reg *fuse* #x028)))
         #xFFFFFFFF)
        ((= off #x000) #x00040000)
        ((= off #x030)
         (let ((v (dev-reg *fuse* #x030)))
           (if (or (logbitp 0 v) (logbitp 0 (dev-reg *fuse* #x02C)))
               (logior v (ash 1 16))
               v)))
        (t (dev-read *fuse* off))))

(defun fuse-ctrl-exec (cmd)
  "execute a T210 FUSE_FUSECTRL command (1=READ, 2=WRITE) synchronously (UNVERIFIED live boot)"
  (declare (type u32 cmd))
  (let* ((idx (logand (dev-reg *fuse* #x004) #x7F))
         (reg-off (+ #x100 (ash idx 2))))
    (declare (type u32 idx reg-off))
    (cond ((= cmd 1)
           (setf (dev-reg *fuse* #x008) (fuse-read reg-off)))
          ((= cmd 2)
           (unless (fuse-locked-p)
             (setf (dev-reg *fuse* reg-off)
                   (logior (dev-reg *fuse* reg-off) (dev-reg *fuse* #x00C)))))))
  (setf (dev-reg *fuse* #x000) #x00040000)
  nil)

(defun fuse-write (off v mask)
  "write a T210 FUSE register at OFF (0..3FFh; UNVERIFIED live boot)"
  (declare (type u32 off v mask))
  (cond ((= off #x000)
         (fuse-ctrl-exec (logand (dev-merge 0 v mask) #x3)))
        ((= off #x004)
         (dev-store *fuse* #x004 v mask))
        ((= off #x008)
         nil)
        ((= off #x00C)
         (unless (fuse-locked-p)
           (dev-store *fuse* #x00C v mask)))
        ((= off #x024)
         (unless (logbitp 0 (dev-reg *fuse* #x02C))
           (dev-store *fuse* #x024 v mask)))
        ((= off #x028)
         ;; FUSE_PRIVATEKEYDISABLE: sticky-1 (write-1-to-set)
         (setf (dev-reg *fuse* #x028) (logior (dev-reg *fuse* #x028) (logand v mask))))
        ((= off #x02C)
         ;; FUSE_DISABLEREGPROGRAM: sticky-1
         (setf (dev-reg *fuse* #x02C) (logior (dev-reg *fuse* #x02C) (logand v mask))))
        ((= off #x030)
         ;; FUSE_WRITE_ACCESS_SW: sticky-1 bit 0, locked once DISABLEREGPROGRAM is set
         (unless (logbitp 0 (dev-reg *fuse* #x02C))
           (setf (dev-reg *fuse* #x030)
                 (logior (dev-reg *fuse* #x030) (logand (logand v mask) 1)))))
        ((and (>= off #x100) (< off #x400))
         ;; Cached fuse words require bypass mode and unlocked write access
         (when (and (logbitp 0 (dev-reg *fuse* #x024))
                    (not (fuse-locked-p)))
           (dev-store *fuse* off v mask)))
        (t (dev-store *fuse* off v mask)))
  nil)

(defun kfuse-read (off)
  "read a T210 KFUSE register at OFF (0..3FFh; UNVERIFIED live boot)"
  (declare (type u32 off))
  (cond ((= off #x080)
         ;; KFUSE_STATE: DONE (16) | CRCPASS (17) | CURADDR (5:0)
         (logior #x30000 (logand *kfuse-curaddr* #x3F)))
        ((= off #x084)
         ;; KFUSE_ERRCOUNT: RO, 0 errors
         0)
        ((= off #x088)
         *kfuse-keyaddr*)
        ((= off #x08C)
         (let* ((addr (logand *kfuse-keyaddr* #xFF))
                (val (if (< addr 144) (aref *kfuse-keys* addr) 0)))
           (declare (type u32 addr val))
           (when (logbitp 16 *kfuse-keyaddr*)
             (let ((next (if (< addr 143) (+ addr 1) 0)))
               (declare (type u32 next))
               (setq *kfuse-keyaddr* (logior (logand *kfuse-keyaddr* #x10000) next))))
           val))
        (t 0)))

(defun kfuse-write (off v mask)
  "write a T210 KFUSE register at OFF (0..3FFh; UNVERIFIED live boot)"
  (declare (type u32 off v mask))
  (when (= off #x088)
    (setq *kfuse-keyaddr* (logand (dev-merge *kfuse-keyaddr* v mask) #x100FF)))
  nil)

;;; ---- the bus ---------------------------------------------------------------------------------

(declaim (type (simple-array (unsigned-byte 32) (6144)) *soc-pages-said*) (type u64 *soc-last-unmapped*))
(defparameter *soc-pages-said* (make-array 6144 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *soc-last-unmapped* 0)

(defun soc-unmapped (pa)
  "an access no device takes: its 4 KiB page named once (in 5000_0000h-7FFF_FFFFh: a block not described
   holds what is written to it, in the wide space)"
  (declare (type u64 pa))
  (setq *soc-unmapped* (+ *soc-unmapped* 1) *soc-last-unmapped* pa)
  (if (and (>= pa #x50000000) (< pa #x80000000))
      (let* ((pg (ash (- pa #x50000000) -12)) (w (ash pg -5)) (b (logand pg 31)))
        (unless (logbitp b (aref *soc-pages-said* w))
          (setf (aref *soc-pages-said* w) (logior (aref *soc-pages-said* w) (ash 1 b)))
          (say 1 "nx soc: no device described at " (hex (logand pa #xFFFFF000) 8) ": its registers hold what is written")))
      (when (= (logand *soc-unmapped* (- *soc-unmapped* 1)) 0)
        (say 1 "nx soc: nothing at " (hex pa 8) ": reads 0, writes dropped")))
  nil)

(defun soc-mmio-plain-p (pa)
  (declare (type u64 pa))
  (and (>= pa #x50000000) (< pa #x80000000)))

(defun bpcache-write (off v mask)
  "the BPMP cache: a maintenance request (MAINT_REQ, 28h) is done at once: INT_RAW_EVENT (48h) MAINT_DONE
   (0); INT_CLEAR (44h) clears raw events ([HEKATE] bdk/soc/bpmp.c). No cache is modelled"
  (declare (type u32 off v mask))
  (cond ((= off #x28) (dev-store *bpcache* off v mask) (dev-set-bits *bpcache* #x48 1))
        ((= off #x44) (dev-clear-bits *bpcache* #x48 (logand v mask)))
        (t (dev-store *bpcache* off v mask)))
  nil)

(defun mselect-read (off)
  "T210 MSELECT (5006_0000h..5006_0FFFh): MSELECT_CONFIG_0 (+00h) and MSELECT_ERROR_STATUS_0 (+5Ch) (UNVERIFIED live boot)"
  (declare (type u32 off))
  (dev-read *mselect* off))

(defun mselect-write (off v mask)
  "T210 MSELECT write: MSELECT_ERROR_STATUS_0 (+5Ch) is W1C; MSELECT_CONFIG_0 (+00h) and other offsets are R/W (UNVERIFIED live boot)"
  (declare (type u32 off v mask))
  (cond ((= off #x5C) (dev-clear-bits *mselect* #x5C (logand v mask)))
        (t (dev-store *mselect* off v mask)))
  nil)

(defun sor1-read (off)
  "T210 SOR1 (5458_0000h..545B_FFFFh): display serial output resource 1 (UNVERIFIED live boot)"
  (declare (type u32 off))
  (dev-read *sor1* off))

(defun sor1-write (off v mask)
  "T210 SOR1 write: SOR_PWR (550h) and SOR_LANE_SEQ_CTL (554h) self-clear SETTING_NEW (bit 31); HDCP BKSV (7A0h/7A4h/870h/874h) and DP_SPARE0 (590h) R/W (UNVERIFIED live boot)"
  (declare (type u32 off v mask))
  (cond ((or (= off #x550) (= off #x554))
         (setf (dev-reg *sor1* off) (logand (dev-merge (dev-reg *sor1* off) v mask) #x7FFFFFFF)))
        (t (dev-store *sor1* off v mask)))
  nil)

(defun dpaux1-read (off)
  "T210 DPAUX1 (545C_0000h..545F_FFFFh): DP_AUXSTAT (03Ch) reports idle 0 (UNVERIFIED live boot)"
  (declare (type u32 off))
  (if (= off #x03C) 0 (dev-read *dpaux1* off)))

(defun dpaux1-write (off v mask)
  "T210 DPAUX1 write: DP_AUXCTL (038h) self-clears TRANSACTREQ (bit 8); DP_AUXSTAT (03Ch) RO; INTR_AUX (058h) W1C (UNVERIFIED live boot)"
  (declare (type u32 off v mask))
  (cond ((= off #x038)
         (setf (dev-reg *dpaux1* #x038) (logand (dev-merge (dev-reg *dpaux1* #x038) v mask) #xFFFFFEFF)))
        ((= off #x03C) nil)
        ((= off #x058) (dev-w1c *dpaux1* #x058 v mask))
        (t (dev-store *dpaux1* off v mask)))
  nil)

(defun soctherm-status-p (off)
  "true if OFF is one of TSENSOR_STATUS0/1 (00Ch/010h, 02Ch/030h, 04Ch/050h, 06Ch/070h)"
  (declare (type u32 off))
  (or (= off #x00C) (= off #x010)
      (= off #x02C) (= off #x030)
      (= off #x04C) (= off #x050)
      (= off #x06C) (= off #x070)))

(defun soctherm-read (off)
  "T210 SOCTHERM (700E_2000h..700E_2FFFh): TSENSOR_STATUS0/1 VALID (bit 31) when CONFIG0.STOP (bit 0) is 0 (UNVERIFIED live boot)"
  (declare (type u32 off))
  (if (soctherm-status-p off)
      (let ((v (dev-read *soctherm* off))
            (cfg (dev-read *soctherm* (logand off #x60))))
        (if (logbitp 0 cfg)
            (logand v #x7FFFFFFF)
            (logior v #x80000000)))
      (dev-read *soctherm* off)))

(defun soctherm-write (off v mask)
  "T210 SOCTHERM write: SENSOR_TEMP1/2 (088h/08Ch) and TSENSOR_STATUS0/1 RO; THERMCTL_INTR_STATUS (0E0h) W1C; THERMCTL_INTR_ENABLE (0E4h) R/W (UNVERIFIED live boot)"
  (declare (type u32 off v mask))
  (cond ((or (= off #x088) (= off #x08C) (soctherm-status-p off)) nil)
        ((= off #x0E0) (dev-w1c *soctherm* #x0E0 v mask))
        (t (dev-store *soctherm* off v mask)))
  nil)

(defun mipi-cal-read (off)
  "T210 MIPI_CAL (700E_3000h..700E_3FFFh): MIPI_CAL_CTRL (+00h), MIPI_CAL_STATUS (+08h, RO, CAL_ACTIVE=0) (UNVERIFIED live boot)"
  (declare (type u32 off))
  (dev-read *mipi-cal* off))

(defun mipi-cal-write (off v mask)
  "T210 MIPI_CAL write: +00h STARTCAL (bit 0) self-clears and sets CAL_DONE (bit 0) in RO +08h (UNVERIFIED live boot)"
  (declare (type u32 off v mask))
  (cond ((= off #x00)
         (dev-store *mipi-cal* #x00 v mask)
         (when (logbitp 0 (logand v mask))
           (dev-clear-bits *mipi-cal* #x00 1)
           (dev-set-bits *mipi-cal* #x08 1)))
        ((= off #x08) nil)
        (t (dev-store *mipi-cal* off v mask)))
  nil)

(defun res-sema-read (off)
  "T210 RES_SEMA (6000_1000h..6000_1FFFh): SHRD_SMP_STA/SET/CLR (+00h/+04h/+08h), INBOX/OUTBOX (+10h/+20h) (UNVERIFIED live boot)"
  (declare (type u32 off))
  (cond ((or (= off #x04) (= off #x08)) (dev-read *res-sema* #x00))
        (t (dev-read *res-sema* off))))

(defun res-sema-write (off v mask)
  "T210 RES_SEMA write: +00h RO, +04h W1S into +00h, +08h W1C into +00h, +10h/+20h and others R/W (UNVERIFIED live boot)"
  (declare (type u32 off v mask))
  (cond ((= off #x00) nil)
        ((= off #x04) (dev-set-bits *res-sema* #x00 (logand v mask)))
        ((= off #x08) (dev-clear-bits *res-sema* #x00 (logand v mask)))
        (t (dev-store *res-sema* off v mask)))
  nil)

(defun arb-sema-read (off)
  "T210 ARB_SEMA (6000_2000h..6000_2FFFh): SMP_GNT_ST/GET/PUT/REQ_ST (+00h..+0Ch) (UNVERIFIED live boot)"
  (declare (type u32 off))
  (cond ((or (= off #x04) (= off #x08)) (dev-read *arb-sema* #x00))
        ((= off #x0C) 0)
        (t (dev-read *arb-sema* off))))

(defun arb-sema-write (off v mask)
  "T210 ARB_SEMA write: +00h/+0Ch RO, +04h W1S into +00h, +08h W1C into +00h (UNVERIFIED live boot)"
  (declare (type u32 off v mask))
  (cond ((or (= off #x00) (= off #x0C)) nil)
        ((= off #x04) (dev-set-bits *arb-sema* #x00 (logand v mask)))
        ((= off #x08) (dev-clear-bits *arb-sema* #x00 (logand v mask)))
        (t (dev-store *arb-sema* off v mask)))
  nil)

(defun ipatch-read (off)
  "T210 IPATCH (6001_DC00h..6001_DFFFh): IPATCH_SELECT (+00h), IPATCH_REGS[0..11] (+04h..+30h) (UNVERIFIED live boot)"
  (declare (type u32 off))
  (dev-read *ipatch* off))

(defun ipatch-write (off v mask)
  "T210 IPATCH write: +00h IPATCH_SELECT (bits 11:0 enable slots 0..11), +04h..+30h IPATCH_REGS[0..11] (UNVERIFIED live boot)"
  (declare (type u32 off v mask))
  (cond ((= off #x00)
         (setf (dev-reg *ipatch* #x00) (logand (dev-merge (dev-reg *ipatch* #x00) v mask) #xFFF)))
        (t (dev-store *ipatch* off v mask)))
  nil)

(defun usb1-read (off)
  "T210 USB1/USBD (7D00_0000h..7D00_3FFFh): +1B8h ENDPTSTAT RO=0, +400h USB_SUSP_CTRL bit 7 = ~bit 11 (UNVERIFIED live boot)"
  (declare (type u32 off))
  (cond ((= off #x1B8) 0)
        ((= off #x400)
         (let ((v (dev-read *usb1* #x400)))
           (declare (type u32 v))
           (if (logbitp 11 v)
               (logand v #xFFFFFF7F)
               (logior v #x00000080))))
        (t (dev-read *usb1* off))))

(defun usb1-write (off v mask)
  "T210 USB1/USBD write: USBCMD/USBSTS/PORTSC1/ENDPT*/USB_SUSP_CTRL semantics (UNVERIFIED live boot)"
  (declare (type u32 off v mask))
  (cond ((= off #x140)
         (let ((nv (logand (dev-merge (dev-reg *usb1* #x140) v mask) #xFFFFFFFD)))
           (declare (type u32 nv))
           (setf (dev-reg *usb1* #x140) nv)
           (when (and (= *soc-irom-loaded* 1) (logbitp 0 nv) (= *usb1-rcm-entered* 0))
             (setq *usb1-rcm-entered* 1)
             (say 1 "nx usb1: RCM mode entered (USBCMD.RUN=1 during iROM coldboot, strap="
                  (hex *soc-strap-opt-a* 8) ")"))))
        ((= off #x144) (dev-w1c *usb1* #x144 v mask))
        ((= off #x174)
         (let* ((old (dev-reg *usb1* #x174))
                (rw-new (logand (dev-merge old v mask) #xFFFFFED5))
                (w1c-new (logand (logand old #x2A) (wrap 32 (lognot (logand v mask))))))
           (declare (type u32 old rw-new w1c-new))
           (setf (dev-reg *usb1* #x174) (logior rw-new w1c-new))))
        ((= off #x1AC) (dev-w1c *usb1* #x1AC v mask))
        ((or (= off #x1B0) (= off #x1B4)) (setf (dev-reg *usb1* off) 0))
        ((= off #x1B8) nil)
        ((= off #x1BC) (dev-w1c *usb1* #x1BC v mask))
        ((= off #x400)
         (setf (dev-reg *usb1* #x400) (logand (dev-merge (dev-reg *usb1* #x400) v mask) #xFFFFFF7F)))
        (t (dev-store *usb1* off v mask)))
  nil)

(defun actmon-read (off)
  "T210 ACTMON (6000_C800h..6000_CBFFh): GLB_STATUS (+000h RO), per-device +080h..+23Fh DEV_AVG_COUNT (+20h) (UNVERIFIED live boot)"
  (declare (type u32 off))
  (if (and (>= off #x080) (< off #x240) (= (logand off #x3F) #x20))
      (let ((base (logand off #xFFFFFFC0)))
        (declare (type u32 base))
        (if (logbitp 31 (dev-reg *actmon* base))
            (dev-reg *actmon* (+ base #x0C))
            (dev-read *actmon* off)))
      (dev-read *actmon* off)))

(defun actmon-write (off v mask)
  "T210 ACTMON write: +000h RO, +004h R/W, per-device +080h..+23Fh: +1Ch/+20h RO, +24h W1C, others R/W (UNVERIFIED live boot)"
  (declare (type u32 off v mask))
  (cond ((= off #x000) nil)
        ((and (>= off #x080) (< off #x240))
         (let ((loc (logand off #x3F)))
           (declare (type u32 loc))
           (cond ((or (= loc #x1C) (= loc #x20)) nil)
                 ((= loc #x24) (dev-w1c *actmon* off v mask))
                 (t (dev-store *actmon* off v mask)))))
        (t (dev-store *actmon* off v mask)))
  nil)

(defun qspi-read (off)
  "T210 QSPI (7041_0000h..7041_0FFFh): FIFO_STATUS preserves #x00400005, TX/RX_FIFO read 0 (UNVERIFIED live boot)"
  (declare (type u32 off))
  (cond ((= off #x014) (logior (dev-read *qspi* #x014) #x00400005))
        ((or (= off #x108) (= off #x188)) 0)
        (t (dev-read *qspi* off))))

(defun qspi-write (off v mask)
  "T210 QSPI write: COMMAND1/DMA_CTL GO self-clears & sets RDY, TRANS_STATUS bit 30 W1C, FIFO_STATUS flush/W1C (UNVERIFIED live boot)"
  (declare (type u32 off v mask))
  (cond ((= off #x000)
         (let ((nv (dev-merge (dev-reg *qspi* #x000) v mask)))
           (declare (type u32 nv))
           (when (logbitp 31 nv)
             (dev-set-bits *qspi* #x010 #x40000000))
           (setf (dev-reg *qspi* #x000) (logand nv #x7FFFFFFF))))
        ((= off #x010)
         (when (logbitp 30 (logand v mask))
           (dev-clear-bits *qspi* #x010 #x40000000)))
        ((= off #x014)
         (let* ((old (dev-reg *qspi* #x014))
                (clr (logand (logand v mask) #xC00001F0)))
           (declare (type u32 old clr))
           (setf (dev-reg *qspi* #x014)
                 (logior (logand old (wrap 32 (lognot (logior clr #x0000C000))))
                         #x00400005))))
        ((= off #x020)
         (let ((nv (dev-merge (dev-reg *qspi* #x020) v mask)))
           (declare (type u32 nv))
           (when (logbitp 31 nv)
             (dev-set-bits *qspi* #x010 #x40000000))
           (setf (dev-reg *qspi* #x020) (logand nv #x7FFFFFFF))))
        ((or (= off #x108) (= off #x188)) nil)
        (t (dev-store *qspi* off v mask)))
  nil)

;; the last 64 device accesses (a repeat of the last one not counted): physical address, value, 1 a write;
;; for the reports of a payload gone wrong (SOC-SAY-ACCESSES)
(declaim (type (simple-array (unsigned-byte 32) (192)) *soc-ring*) (type u32 *soc-ring-n*))
(defparameter *soc-ring* (make-array 192 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *soc-ring-n* 0)

;; TEMPORARY, a throwaway kit's: how often each device register is read and written (addresses and counts, no values)
(declaim (type (simple-array (unsigned-byte 32) (98304)) *tmp-reg*) (type u32 *tmp-reg-lost*))
(defparameter *tmp-reg* (make-array 98304 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *tmp-reg-lost* 0)
(defun tmp-count (pa w)
  (declare (type u32 pa w))
  (let ((h (ldb (byte 15 17) (wrap 32 (* (ash pa -2) 2654435761)))) (left 400))
    (declare (type u32 h left))
    (loop while (and (> left 0) (/= (aref *tmp-reg* (* 3 h)) 0) (/= (aref *tmp-reg* (* 3 h)) pa)) do
      (setq h (logand (+ h 1) 32767) left (- left 1)))
    (if (= left 0)
        (setq *tmp-reg-lost* (wrap 32 (+ *tmp-reg-lost* 1)))
        (let ((k (+ (* 3 h) 1 w)))
          (setf (aref *tmp-reg* (* 3 h)) pa)
          (unless (= (aref *tmp-reg* k) #xFFFFFFFF) (setf (aref *tmp-reg* k) (+ (aref *tmp-reg* k) 1))))))
  nil)
(defun tmp-say-regs ()
  (say 0 "regs: lost " (udec *tmp-reg-lost*))
  (dotimes (h 32768)
    (unless (= (aref *tmp-reg* (* 3 h)) 0)
      (say 0 "regs: " (hex (aref *tmp-reg* (* 3 h)) 8) " " (udec (aref *tmp-reg* (+ (* 3 h) 1))) " " (udec (aref *tmp-reg* (+ (* 3 h) 2))))))
  nil)

(defun soc-note (pa v w)
  (declare (type u64 pa) (type u32 v w))
  (unless (or (< pa #x50000000) (>= pa #x80000000) (= pa #x60005010)
              (and (>= pa +tzram+) (< pa (+ +tzram+ +tzram-size+))))
    (tmp-count (logand (wrap 32 pa) #xFFFFFFFC) w)
    (let ((last (* 3 (logand (- *soc-ring-n* 1) 63))))
      (unless (and (> *soc-ring-n* 0) (= (aref *soc-ring* last) (wrap 32 pa))
                   (= (aref *soc-ring* (+ last 1)) v) (= (aref *soc-ring* (+ last 2)) w))
        (let ((k (* 3 (logand *soc-ring-n* 63))))
          ;; --log 2: an access to the APE's space (702C_0000h-702F_FFFFh, no device of it described), a
          ;; run of the same access said once
          (when (and (>= pa #x702C0000) (< pa #x70300000))
            (if (= w 1)
                (say 2 "nx soc: APE write " (hex pa 8) " " (hex v 8))
                (say 2 "nx soc: APE read " (hex pa 8) " " (hex v 8))))
          ;; and to XUSB's: the host (7009_0000h-7009_FFFFh, PADCTL at its F000h) and the device (700D_0000h-700D_9FFFh)
          (when (or (and (>= pa #x70090000) (< pa #x700A0000)) (and (>= pa #x700D0000) (< pa #x700DA000)))
            (if (= w 1)
                (say 2 "nx soc: XUSB write " (hex pa 8) " " (hex v 8))
                (say 2 "nx soc: XUSB read " (hex pa 8) " " (hex v 8))))
          (setf (aref *soc-ring* k) (wrap 32 pa) (aref *soc-ring* (+ k 1)) v (aref *soc-ring* (+ k 2)) w)
          (setq *soc-ring-n* (+ *soc-ring-n* 1))))))
  nil)

(defun soc-say-accesses ()
  "the last 64 device accesses, oldest first"
  (let ((n (min 64 *soc-ring-n*)))
    (dotimes (j n)
      (let ((k (* 3 (logand (+ (- *soc-ring-n* n) j) 63))))
        (say 0 "  " (udec (aref *soc-ring* (+ k 2))) " " (hex (aref *soc-ring* k) 8) " "
             (hex (aref *soc-ring* (+ k 1)) 8)))))
  nil)

(defun soc-tsec-keys ()
  "the SE's key slots 12 (the TSEC key) and 13 (the TSEC root key) as a keygen firmware leaves them ([AMS]
   libexosphere pkg1_se_key_slots.hpp: AesKeySlot_Tsec, AesKeySlot_TsecRoot): the HLE answer's half on the board"
  (dotimes (i 8) (setf (aref (tse-keys *se*) (+ (* 16 12) i)) 0 (aref (tse-keys *se*) (+ (* 16 13) i)) 0))
  (dotimes (i 4)
    (setf (aref (tse-keys *se*) (+ (* 16 12) i)) (aref *tsec-keys* i)
          (aref (tse-keys *se*) (+ (* 16 13) i)) (aref *tsec-keys* (+ 4 i))))
  nil)

(defun soc-irom-disabled-p ()
  "true when SB_CSR.PIROM_DISABLE (6000_C200h bit 4) locks out the internal boot ROM"
  (logbitp 4 (dev-reg *sb* #x200)))

(defun soc-irom-read32 (off)
  "read a little-endian word from the loaded T210 iROM at byte offset OFF with live IPATCH halfword patching; 0 when unloaded or disabled"
  (declare (type u64 off))
  (if (or (= *soc-irom-loaded* 0) (soc-irom-disabled-p) (> (+ off 3) (- +irom-size+ 1)))
      0
      (let ((w (logior (aref *soc-irom* off)
                       (ash (aref *soc-irom* (+ off 1)) 8)
                       (ash (aref *soc-irom* (+ off 2)) 16)
                       (ash (aref *soc-irom* (+ off 3)) 24)))
            (sel (dev-reg *ipatch* #x00)))
        (declare (type u32 w sel))
        (when (and (< off +irom-size+) (/= sel 0))
          (let ((hw0 (wrap 32 (ash off -1)))
                (hw1 (wrap 32 (ash (+ off 2) -1))))
            (declare (type u32 hw0 hw1))
            (dotimes (slot 12)
              (when (logbitp slot sel)
                (let* ((reg (dev-reg *ipatch* (+ #x04 (ash slot 2))))
                       (poff (ash reg -16))
                       (pval (logand reg #xFFFF)))
                  (declare (type u32 reg poff pval))
                  (when (= poff hw0)
                    (setq w (logior (logand w #xFFFF0000) pval)))
                  (when (= poff hw1)
                    (setq w (logior (logand w #x0000FFFF) (ash pval 16)))))))))
        w)))

(defun soc-load-irom (buf len)
  "load LEN bytes (1..+IROM-SIZE+) from flat guest/stage address BUF into *SOC-IROM* -> 1 on success, 0 on bad LEN"
  (declare (type u32 buf len))
  (if (or (= len 0) (> len +irom-size+))
      0
      (progn
        (dotimes (i len)
          (setf (aref *soc-irom* i) (mem-read 8 (+ buf i))))
        (loop for i from len below +irom-size+ do
          (setf (aref *soc-irom* i) 0))
        (setq *soc-irom-loaded* 1)
        (soc-init-evp-defaults)
        1)))

(defun soc-load-fuse-word (off val)
  "populate cached T210 FUSE register at OFF (100h..3FCh) directly at coldboot, bypassing FUSEBYPASS"
  (declare (type u32 off val))
  (when (and (>= off #x100) (< off #x400))
    (setf (dev-reg *fuse* (logand off #x3FC)) val))
  nil)

(defun soc-load-fuses (buf len)
  "load a raw 1024-byte T210 FUSE register image from flat BUF (words 100h..3FCh) -> 1 on success, 0 otherwise"
  (declare (type u32 buf len))
  (if (/= len #x400)
      0
      (progn
        (loop for off from #x100 below #x400 by 4 do
          (setf (dev-reg *fuse* off) (mem-read 32 (+ buf off) :le)))
        1)))

(defun soc-sbk ()
  "the SE's key slot 14 as the boot ROM leaves it: the SBK, *TSEC-KEYS* words 8-11 (zeros when --keys has no
   secure_boot_key: a console of its own, whose device and BIS keys tools/emummc derives the same way).
   Also mirrors the SBK into FUSE_PRIVATE_KEY0..3 (1A4h..1B0h)."
  (dotimes (i 8) (setf (aref (tse-keys *se*) (+ (* 16 14) i)) 0))
  (dotimes (i 4)
    (let ((w (aref *tsec-keys* (+ 8 i))))
      (setf (aref (tse-keys *se*) (+ (* 16 14) i)) w
            (dev-reg *fuse* (+ #x1A4 (* 4 i))) w)))
  nil)

;; The XUSB complex's windows ([T210TRM] 2.1, Table 1: XUSB_HOST 7009_0000h-7009_9FFFh, XUSB_PADCTL
;; 7009_F000h, XUSB_DEV 700D_0000h-700D_9FFFh; the host's and the device's IPFS at their 9000h and PCI config at
;; their 8000h, 22.16.8, 22.16.9, 22.16.13, 22.16.14): the blocks of dev/soc/tegra/xusb.lisp
(defun soc-xusb-block-p (w)
  (declare (type u64 w))
  (or (and (>= w #x70090000) (< w #x7009A000)) (and (>= w #x7009F000) (< w #x700A0000))
      (and (>= w #x700D0000) (< w #x700DA000))))

(defun soc-xusb-block (w)
  (declare (type u64 w))
  (cond ((>= w #x700D9000) 4) ((>= w #x700D8000) 5) ((>= w #x700D0000) 6)
        ((>= w #x7009F000) 0) ((>= w #x70099000) 1) ((>= w #x70098000) 2) (t 3)))

(defun soc-xusb-offset (w)
  "the byte offset in its block: the xHCI's and the device controller's windows are 32 KiB (their registers in
   the first 16), the others 4 KiB"
  (declare (type u64 w))
  (if (or (< w #x70098000) (and (>= w #x700D0000) (< w #x700D8000))) (logand w #x3FFF) (logand w #xFFF)))

;; Minimal T210 Falcon media engine MMIO model (UNVERIFIED live boot):
;; 0=VIC 5434_0000h, 1=NVJPG 5438_0000h, 2=NVDEC 5448_0000h, 3=NVENC 544C_0000h.
(defun soc-media-read (eng off)
  (declare (type u32 eng off))
  (cond ((= off #x1008) (aref *media-irqstat* eng))
        ((= off #x1018) (aref *media-irqmask* eng))
        ((= off #x1040) (aref *media-mailbox0* eng))
        ((= off #x1044) (aref *media-mailbox1* eng))
        ((= off #x1048) (aref *media-scratch* eng))
        ((= off #x104C) 0)                                  ; FALCON_IDLESTATE: idle
        ((= off #x1100) (aref *media-cpuctl* eng))
        ((= off #x1104) (aref *media-bootvec* eng))
        ((= off #x1108) #x00000404)                         ; FALCON_HWCFG: minimal IMEM/DMEM config
        ((= off #x110C) (aref *media-dmactl* eng))
        (t 0)))

(defun soc-media-write (eng off v mask)
  (declare (type u32 eng off v mask))
  (let ((w (logand v mask)))
    (declare (type u32 w))
    (cond ((= off #x1000) (setf (aref *media-irqstat* eng) (logior (aref *media-irqstat* eng) w)))
          ((= off #x1004) (setf (aref *media-irqstat* eng) (logand (aref *media-irqstat* eng) (wrap 32 (lognot w)))))
          ((= off #x1010) (setf (aref *media-irqmask* eng) (logior (aref *media-irqmask* eng) w)))
          ((= off #x1014) (setf (aref *media-irqmask* eng) (logand (aref *media-irqmask* eng) (wrap 32 (lognot w)))))
          ((= off #x1040) (setf (aref *media-mailbox0* eng) (dev-merge (aref *media-mailbox0* eng) v mask)))
          ((= off #x1044) (setf (aref *media-mailbox1* eng) (dev-merge (aref *media-mailbox1* eng) v mask)))
          ((= off #x1048) (setf (aref *media-scratch* eng) (dev-merge (aref *media-scratch* eng) v mask)))
          ((= off #x1100)
           (let ((nv (dev-merge (aref *media-cpuctl* eng) v mask)))
             ;; Writing STARTCPU (bit 1) sets HALTED (bit 4) at once so boot-wait loops do not hang.
             (setf (aref *media-cpuctl* eng)
                   (if (logbitp 1 nv) (logior (logand nv (lognot 2)) #x10) nv))))
          ((= off #x1104) (setf (aref *media-bootvec* eng) (dev-merge (aref *media-bootvec* eng) v mask)))
          ((= off #x110C) (setf (aref *media-dmactl* eng) (dev-merge (aref *media-dmactl* eng) v mask)))
          (t nil)))
  nil)

(defun soc-read32 (pa)
  "the aligned word at physical PA"
  (declare (type u64 pa))
  (let ((v (soc-read32-at pa)))
    (soc-note pa v 0)
    v))

(defun soc-read32-at (pa)
  (declare (type u64 pa))
  (unless (or (< pa #x50000000) (>= pa #x80000000)) (setq *soc-last-read* pa))
  (let ((w (logand pa (lognot 3))))
    (cond ((and (>= w +irom+) (< w (+ +irom+ +irom-size+)))
           (if (or (= *soc-irom-loaded* 0) (soc-irom-disabled-p))
               0
               (soc-irom-read32 (- w +irom+))))
          ((and (< w +irom-vec-size+) (= *soc-irom-loaded* 1))
           (if (soc-irom-disabled-p)
               0
               (soc-irom-read32 w)))
          ((and (>= w +iram+) (< w (+ +iram+ +iram-size+))) (dev-dma-read32 w))
          ((and (>= w +tzram+) (< w (+ +tzram+ +tzram-size+)))
           (if (and (= *soc-ns* 1) (logbitp 0 (dev-reg *se* #x004)))
               (progn (setq *soc-tzram-denied* (wrap 32 (+ *soc-tzram-denied* 1))) 0)
               (dev-dma-read32 w)))
          ((and (>= w +dram+) (< w (+ +dram+ *dram-size*)))
           (if (and (/= *soc-ns* 0) (tmc-dram-denied-p *mc* w *soc-ns*))
               (progn (setq *soc-tzdram-denied* (wrap 32 (+ *soc-tzdram-denied* 1))) 0)
               (dev-dma-read32 w)))
          ((and (>= w #x50000000) (< w #x50004000)) (th1x-read *host1x* (logand w #x3FFF)))
          ((and (>= w #x50040000) (< w #x50041000)) (dev-read *bpcache* (logand w #xFFF)))
          ((and (>= w #x50041000) (< w #x50042000)) (gic-dist-read *gic* *soc-cpu* *soc-ns* (logand w #xFFF)))
          ((and (>= w #x50042000) (< w #x50044000)) (gic-cpu-read *gic* *soc-cpu* *soc-ns* (logand w #x1FFF)))
          ((and (>= w #x50060000) (< w #x50061000)) (mselect-read (logand w #xFFF)))
          ((and (>= w #x54200000) (< w #x54240000)) (tdc-read *dc* (logand w #x3FFFF)))
          ((and (>= w #x54240000) (< w #x54280000)) (tdc-read *dcb* (logand w #x3FFFF)))
          ((and (>= w #x54300000) (< w #x54340000)) (tdsi-read *dsi* (logand w #x3FFFF)))
          ((and (>= w #x54340000) (< w #x54350000)) (soc-media-read 0 (logand w #xFFFF)))
          ((and (>= w #x54380000) (< w #x54390000)) (soc-media-read 1 (logand w #xFFFF)))
          ((and (>= w #x54480000) (< w #x54490000)) (soc-media-read 2 (logand w #xFFFF)))
          ((and (>= w #x544C0000) (< w #x544D0000)) (soc-media-read 3 (logand w #xFFFF)))
          ((and (>= w #x54500000) (< w #x54540000)) (ttsec-read *tsec* (logand w #x3FFFF)))
          ((and (>= w #x54580000) (< w #x545C0000)) (sor1-read (logand w #x3FFFF)))
          ((and (>= w #x545C0000) (< w #x54600000)) (dpaux1-read (logand w #x3FFFF)))
          ((and (>= w #x60001000) (< w #x60002000)) (res-sema-read (logand w #xFFF)))
          ((and (>= w #x60002000) (< w #x60003000)) (arb-sema-read (logand w #xFFF)))
          ((and (>= w #x60004000) (< w #x60004600)) (lic-read (logand w #xFFF)))
          ((and (>= w #x60005000) (< w #x60006000)) (tmr-read (logand w #xFFF)))
          ((and (>= w #x60006000) (< w #x60007000)) (car-read (logand w #xFFF)))
          ((and (>= w #x60007000) (< w #x60008000)) (flow-read (logand w #xFFF)))
          ((and (>= w #x6000C000) (< w #x6000C800)) (dev-read *sb* (logand w #x7FF)))
          ((and (>= w #x6000C800) (< w #x6000CC00)) (actmon-read (logand w #x3FF)))
          ((and (>= w #x6000D000) (< w #x6000E000)) (tgpio-read *gpio* (logand w #xFFF)))
          ((and (>= w #x6000F000) (< w #x6000F400)) (evp-read (logand w #x3FF)))
          ((and (>= w #x6001DC00) (< w #x6001E000)) (ipatch-read (logand w #x3FF)))
          ((and (>= w #x60020000) (< w #x60021400)) (tapb-read *apbdma* (- w #x60020000)))
          ((and (>= w #x70000000) (< w #x70001000)) (dev-read *misc* (logand w #xFFF)))
          ((and (>= w #x70006000) (< w #x70006500)) (soc-uart-read (logand w #xFFF)))
          ((and (>= w #x7000A000) (< w #x7000A100)) (pwm-read (logand w #xFF)))
          ((and (>= w #x70003000) (< w #x70004000)) (dev-read *pinmux* (logand w #xFFF)))
          ((and (>= w #x7000C000) (< w #x7000D200)) (soc-i2c-read w))
          ((and (>= w #x7000D400) (< w #x7000DC00)) (soc-spi-read w))
          ((and (>= w #x7000E000) (< w #x7000E400)) (rtc-read (logand w #x3FF)))
          ((and (>= w #x7000E400) (< w #x7000F000)) (pmc-read (- w #x7000E400)))
          ((and (>= w #x700E2000) (< w #x700E3000)) (soctherm-read (logand w #xFFF)))
          ((and (>= w #x700E3000) (< w #x700E4000)) (mipi-cal-read (logand w #xFFF)))
          ((and (>= w #x700F0000) (< w #x700F1000)) (sysctr-read (logand w #xFFF)))
          ((and (>= w #x70100000) (< w #x70101000)) (sysctr1-read (logand w #xFFF)))
          ((and (>= w #x70410000) (< w #x70411000)) (qspi-read (logand w #xFFF)))
          ((and (>= w #x7000F800) (< w #x7000FC00)) (fuse-read (logand w #x3FF)))
          ((and (>= w #x7000FC00) (< w #x70010000)) (kfuse-read (logand w #x3FF)))
          ((and (>= w #x70012000) (< w #x70014000)) (tse-read-ns *se* (logand w #x1FFF) *soc-ns*))
          ((or (and (>= w #x70019000) (< w #x7001A000)) (and (>= w #x7001C000) (< w #x7001E000)))
           (tmc-read *mc* (logand w #xFFF)))
          ((and (>= w #x7001B000) (< w #x7001C000)) (temc-read *emc0* (logand w #xFFF)))
          ((and (>= w #x7001E000) (< w #x7001F000)) (temc-read *emc0* (logand w #xFFF)))
          ((and (>= w #x7001F000) (< w #x70020000)) (temc-read *emc1* (logand w #xFFF)))
          ((and (>= w #x700B0000) (< w #x700B0800)) (soc-sdmmc-read w))
          ((soc-xusb-block-p w) (txusb-read *xusb* (soc-xusb-block w) (soc-xusb-offset w)))
          ((and (>= w #x702C0000) (< w #x70300000)) (ape-read32-lines w))
          ((and (>= w #x70110000) (< w #x70110400)) (tdfll-read *dfll* (logand w #x3FF) *soc-us*))
          ((and (>= w #x7D000000) (< w #x7D004000)) (usb1-read (logand w #x3FFF)))
          ;; the GM20B's BAR0 (dev/soc/tegra/gm20b.lisp)
          ((and (>= w #x57000000) (< w #x58000000)) (tgm20b-read (logand w #xFFFFFF)))
          ((and (>= w #x58000000) (< w #x59000000)) (tgm20b-bar1-read *mc* (logand w #xFFFFFF)))
          (t (soc-unmapped pa) (if (soc-mmio-plain-p w) (dev-dma-read32 w) 0)))))

(defun soc-write32 (pa v mask)
  "the byte lanes MASK selects of V to the aligned word at physical PA"
  (declare (type u64 pa) (type u32 v mask))
  (soc-note pa v 1)
  (let ((w (logand pa (lognot 3))))
    (cond ((and (>= w +irom+) (< w (+ +irom+ +irom-size+))) nil)
          ((and (< w +irom-vec-size+) (= *soc-irom-loaded* 1)) nil)
          ((and (>= w +iram+) (< w (+ +iram+ +iram-size+)))
           (dev-dma-write32 w (dev-merge (dev-dma-read32 w) v mask)))
          ((and (>= w +dram+) (< w (+ +dram+ *dram-size*)))
           (if (and (/= *soc-ns* 0) (tmc-dram-denied-p *mc* w *soc-ns*))
               (setq *soc-tzdram-denied* (wrap 32 (+ *soc-tzdram-denied* 1)))
               (dev-dma-write32 w (dev-merge (dev-dma-read32 w) v mask))))
          ((and (>= w +tzram+) (< w (+ +tzram+ +tzram-size+)))
           (if (and (= *soc-ns* 1) (logbitp 0 (dev-reg *se* #x004)))
               (setq *soc-tzram-denied* (wrap 32 (+ *soc-tzram-denied* 1)))
               (dev-dma-write32 w (dev-merge (dev-dma-read32 w) v mask))))
          ((and (>= w #x50000000) (< w #x50004000)) (th1x-write *host1x* (logand w #x3FFF) v mask))
          ((and (>= w #x50040000) (< w #x50041000)) (bpcache-write (logand w #xFFF) v mask))
          ((and (>= w #x50041000) (< w #x50042000)) (gic-dist-write *gic* *soc-cpu* *soc-ns* (logand w #xFFF) v mask))
          ((and (>= w #x50042000) (< w #x50044000)) (gic-cpu-write *gic* *soc-cpu* *soc-ns* (logand w #x1FFF) v mask))
          ((and (>= w #x50060000) (< w #x50061000)) (mselect-write (logand w #xFFF) v mask))
          ((and (>= w #x54200000) (< w #x54240000))
           (tdc-write *dc* (logand w #x3FFFF) v mask)
           ;; DC_CMD_GENERAL_INCR_SYNCPT: its sync point now, or at a frame (dc.lisp, [T210TRM] 24.5.6)
           (when (and (= (logand w #x3FFFF) 0) (logbitp 0 mask))
             (let ((i (tdc-general-syncpt *dc* v)))
               (unless (= i +dc-no-syncpt+) (th1x-incr *host1x* i)))))
          ((and (>= w #x54240000) (< w #x54280000))
           (tdc-write *dcb* (logand w #x3FFFF) v mask)
           (when (and (= (logand w #x3FFFF) 0) (logbitp 0 mask))
             (let ((i (tdc-general-syncpt *dcb* v)))
               (unless (= i +dc-no-syncpt+) (th1x-incr *host1x* i)))))
          ((and (>= w #x54300000) (< w #x54340000)) (tdsi-write *dsi* (logand w #x3FFFF) v mask))
          ((and (>= w #x54340000) (< w #x54350000)) (soc-media-write 0 (logand w #xFFFF) v mask))
          ((and (>= w #x54380000) (< w #x54390000)) (soc-media-write 1 (logand w #xFFFF) v mask))
          ((and (>= w #x54480000) (< w #x54490000)) (soc-media-write 2 (logand w #xFFFF) v mask))
          ((and (>= w #x544C0000) (< w #x544D0000)) (soc-media-write 3 (logand w #xFFFF) v mask))
          ((and (>= w #x54500000) (< w #x54540000))
           (let ((n (ttsec-answered *tsec*)))
             (ttsec-write *tsec* (logand w #x3FFFF) v mask)
             (unless (= n (ttsec-answered *tsec*)) (soc-tsec-keys))))
          ((and (>= w #x54580000) (< w #x545C0000)) (sor1-write (logand w #x3FFFF) v mask))
          ((and (>= w #x545C0000) (< w #x54600000)) (dpaux1-write (logand w #x3FFFF) v mask))
          ((and (>= w #x60001000) (< w #x60002000)) (res-sema-write (logand w #xFFF) v mask))
          ((and (>= w #x60002000) (< w #x60003000)) (arb-sema-write (logand w #xFFF) v mask))
          ((and (>= w #x60004000) (< w #x60004600)) (lic-write (logand w #xFFF) v mask))
          ((and (>= w #x60005000) (< w #x60006000)) (tmr-write (logand w #xFFF) v mask))
          ((and (>= w #x60006000) (< w #x60007000)) (car-write (logand w #xFFF) v mask))
          ((and (>= w #x60007000) (< w #x60008000)) (flow-write (logand w #xFFF) v mask))
          ((and (>= w #x6000C000) (< w #x6000C800)) (sb-write (logand w #x7FF) v mask))
          ((and (>= w #x6000C800) (< w #x6000CC00)) (actmon-write (logand w #x3FF) v mask))
          ((and (>= w #x6000D000) (< w #x6000E000))
           (tgpio-write *gpio* (logand w #xFFF) v mask)
           (soc-bt-reset-line))
          ((and (>= w #x6000F000) (< w #x6000F400)) (evp-write (logand w #x3FF) v mask))
          ((and (>= w #x6001DC00) (< w #x6001E000)) (ipatch-write (logand w #x3FF) v mask))
          ((and (>= w #x60020000) (< w #x60021400))
           (tapb-write *apbdma* (- w #x60020000) v mask)
           (soc-apbdma-run))
          ((and (>= w #x70000000) (< w #x70001000)) (misc-write (logand w #xFFF) v mask))
          ((and (>= w #x70003000) (< w #x70004000)) (pinmux-write (logand w #xFFF) v mask))
          ((and (>= w #x70006000) (< w #x70006500)) (soc-uart-write (logand w #xFFF) v mask))
          ((and (>= w #x7000A000) (< w #x7000A100)) (pwm-write (logand w #xFF) v mask))
          ((and (>= w #x7000C000) (< w #x7000D200)) (soc-i2c-write w v mask))
          ((and (>= w #x7000D400) (< w #x7000DC00)) (soc-spi-write w v mask))
          ((and (>= w #x7000E000) (< w #x7000E400)) (rtc-write (logand w #x3FF) v mask))
          ((and (>= w #x7000E400) (< w #x7000F000)) (pmc-write (- w #x7000E400) v mask))
          ((and (>= w #x700E2000) (< w #x700E3000)) (soctherm-write (logand w #xFFF) v mask))
          ((and (>= w #x700E3000) (< w #x700E4000)) (mipi-cal-write (logand w #xFFF) v mask))
          ((and (>= w #x700F0000) (< w #x700F1000)) (sysctr-write (logand w #xFFF) v mask))
          ((and (>= w #x70100000) (< w #x70101000)) nil)
          ((and (>= w #x70410000) (< w #x70411000)) (qspi-write (logand w #xFFF) v mask))
          ((and (>= w #x7000F800) (< w #x7000FC00)) (fuse-write (logand w #x3FF) v mask))
          ((and (>= w #x7000FC00) (< w #x70010000)) (kfuse-write (logand w #x3FF) v mask))
          ((and (>= w #x70012000) (< w #x70014000))
           (let ((se-off (logand w #x1FFF)))
             (declare (type u32 se-off))
             (unless (and (= se-off #x008) (logbitp 0 (dev-reg *pmc* #x0F4)))
               (tse-write-ns *se* se-off v mask *soc-ns*))))
          ((or (and (>= w #x70019000) (< w #x7001A000)) (and (>= w #x7001C000) (< w #x7001E000)))
           (tmc-write-ns *mc* (logand w #xFFF) v mask *soc-ns*))
          ;; EMC's broadcast window writes both channels
          ((and (>= w #x7001B000) (< w #x7001C000))
           (temc-write *emc0* (logand w #xFFF) v mask) (temc-write *emc1* (logand w #xFFF) v mask))
          ((and (>= w #x7001E000) (< w #x7001F000)) (temc-write *emc0* (logand w #xFFF) v mask))
          ((and (>= w #x7001F000) (< w #x70020000)) (temc-write *emc1* (logand w #xFFF) v mask))
          ((and (>= w #x700B0000) (< w #x700B0800)) (soc-sdmmc-write w v mask))
          ((soc-xusb-block-p w) (txusb-write *xusb* (soc-xusb-block w) (soc-xusb-offset w) v mask))
          ((and (>= w #x702C0000) (< w #x70300000)) (ape-write32 w v mask))
          ((and (>= w #x70110000) (< w #x70110400)) (tdfll-write *dfll* (logand w #x3FF) v mask *soc-us*))
          ((and (>= w #x7D000000) (< w #x7D004000)) (usb1-write (logand w #x3FFF) v mask))
          ((and (>= w #x57000000) (< w #x58000000)) (tgm20b-write (logand w #xFFFFFF) v mask))
          ((and (>= w #x58000000) (< w #x59000000)) (tgm20b-bar1-write *mc* (logand w #xFFFFFF) v mask))
          (t (soc-unmapped pa)
             (when (soc-mmio-plain-p w) (dev-dma-write32 w (dev-merge (dev-dma-read32 w) v mask))))))
  nil)

(defun soc-i2c-read (w)
  (declare (type u64 w))
  (let* ((o (- w #x7000C000))
         (v (cond ((< o #x400) (ti2c-read *i2c1* (logand o #xFF)))
                  ((< o #x500) (ti2c-read *i2c2* (logand o #xFF)))
                  ((< o #x700) (ti2c-read *i2c3* (logand o #xFF)))
                  ((< o #x1000) (ti2c-read *i2c4* (logand o #xFF)))
                  ((< o #x1100) (ti2c-read *i2c5* (logand o #xFF)))
                  (t (ti2c-read *i2c6* (logand o #xFF))))))
    (when (< o #x400) (soc-pd-alert))
    v))

(defun soc-i2c-write (w v mask)
  (declare (type u64 w) (type u32 v mask))
  (let ((o (- w #x7000C000)))
    (cond ((< o #x400) (ti2c-write *i2c1* (logand o #xFF) v mask) (soc-pd-alert))
          ((< o #x500) (ti2c-write *i2c2* (logand o #xFF) v mask))
          ((< o #x700) (ti2c-write *i2c3* (logand o #xFF) v mask))
          ((< o #x1000) (ti2c-write *i2c4* (logand o #xFF) v mask))
          ((< o #x1100) (ti2c-write *i2c5* (logand o #xFF) v mask))
          (t (ti2c-write *i2c6* (logand o #xFF) v mask)))))

(defun soc-spi-read (w)
  (declare (type u64 w))
  (let ((o (logand w #x1FF)) (n (ldb (byte 2 9) (- w #x7000D400))))
    (cond ((= n 0) (tspi-read *spi1* o)) ((= n 1) (tspi-read *spi2* o))
          ((= n 2) (tspi-read *spi3* o)) (t (tspi-read *spi4* o)))))

(defun soc-spi-write (w v mask)
  (declare (type u64 w) (type u32 v mask))
  (let ((o (logand w #x1FF)) (n (ldb (byte 2 9) (- w #x7000D400))))
    (cond ((= n 0) (tspi-write *spi1* o v mask)) ((= n 1) (tspi-write *spi2* o v mask))
          ((= n 2) (tspi-write *spi3* o v mask)) (t (tspi-write *spi4* o v mask)))))

(defun sdhci-iova (h a)
  "an SDMMC controller's bus address through the MC's SMMU, by its ASID register (SDHCI-CLIENT)"
  (declare (type sdhci h) (type u64 a))
  (if (= (sdhci-client h) 0) a (tmc-translate *mc* (sdhci-client h) a)))

(defun tse-iova (s a)
  "the SE's bus address through the MC's SMMU (MC_SMMU_SE_ASID, ABCh: spl's device address space, its linked
   lists from 8000_0000h, [AMS] spl_api_impl.cpp); an address below DRAM (IRAM, TZRAM: the secure monitor's own
   buffers) as it is. A model's choice, *unverified*: the T210's SE reaching the secure memories past the SMMU"
  (declare (type tegra-se s) (type u64 a) (ignore s))
  (if (< a #x80000000) a (tmc-translate *mc* #xABC a)))

(defun soc-sdmmc-read (w)
  (declare (type u64 w))
  (let ((o (logand w #x1FF)) (n (ldb (byte 2 9) w)))
    (cond ((= n 0) (tsdmmc-read *sdmmc1* o)) ((= n 1) (tsdmmc-read *sdmmc2* o))
          ((= n 2) (tsdmmc-read *sdmmc3* o)) (t (tsdmmc-read *sdmmc4* o)))))

(defun soc-sdmmc-write (w v mask)
  (declare (type u64 w) (type u32 v mask))
  (let ((o (logand w #x1FF)) (n (ldb (byte 2 9) w)))
    (when (and (= n 3) (or (= (logand o #x1FC) #x28) (= (logand o #x1FC) #x2C)))
      (let ((new (dev-merge (dev-read *sdmmc4* (logand o #x1FC)) v mask)))
        (unless (= new (dev-read *sdmmc4* (logand o #x1FC)))
          (say 1 "tmp: sdmmc4 " (hex o 3) " := " (hex new 8) " at " (udec *soc-us*) " us"))))
    (cond ((= n 0) (tsdmmc-write *sdmmc1* o v mask)) ((= n 1) (tsdmmc-write *sdmmc2* o v mask))
          ((= n 2) (tsdmmc-write *sdmmc3* o v mask)) (t (tsdmmc-write *sdmmc4* o v mask)))
    ;; with --log 2: each command, and the interrupt status it leaves
    (when (and (= o #x0C) (logbitp 31 mask))
      (let ((h (cond ((= n 0) *sdmmc1*) ((= n 1) *sdmmc2*) ((= n 2) *sdmmc3*) (t *sdmmc4*))))
        (say 2 "nx sdmmc" (udec (+ n 1)) ": CMD" (udec (ldb (byte 6 24) v)) " arg " (hex (dev-read h 8) 8)
             " status " (hex (dev-read h #x30) 8) " blocks " (hex (dev-read h 4) 8) " adma " (hex (dev-read h #x5C) 8)
             (hex (dev-read h #x58) 8) " sdma " (hex (dev-read h 0) 8))))))

;;; ---- accesses of 8, 16 and 32 bits, as a CPU makes them ------------------------------------

(defun soc-read (pa size)
  "SIZE bytes (1, 2, 4) at physical PA, little-endian"
  (declare (type u64 pa) (type u32 size))
  (dev-lane-value (soc-read32 pa) pa size))

(defun soc-write (pa size v)
  "SIZE bytes (1, 2, 4) of V to physical PA"
  (declare (type u64 pa) (type u32 size v))
  (soc-write32 pa (wrap 32 (ash v (dev-lane-shift pa))) (dev-lane-mask pa size)))
