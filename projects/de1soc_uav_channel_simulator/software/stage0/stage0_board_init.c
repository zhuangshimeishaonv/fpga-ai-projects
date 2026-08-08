// SPDX-License-Identifier: GPL-2.0+
/*
 * DE1-SoC bare-metal DDR bring-up stage0.
 *
 * This file intentionally replaces only U-Boot's Gen5 SPL board entry in a
 * disposable build tree.  It uses Intel/Altera's clock, IOCSR and DDR PHY
 * implementation, but it never enters the U-Boot boot flow and never loads an
 * operating system.  The program is loaded into HPS OCRAM and run over JTAG.
 */

#include <common.h>
#include <asm/io.h>
#include <asm/arch/reset_manager.h>
#include <asm/arch/system_manager.h>
#include <asm/arch/freeze_controller.h>
#include <asm/arch/clock_manager.h>
#include <asm/arch/fpga_manager.h>
#include <asm/arch/misc.h>
#include <asm/arch/scan_manager.h>
#include <asm/arch/sdram.h>
#include <spl.h>

struct socfpga_sdr;

extern int sdram_mmr_init_full(struct socfpga_sdr_ctrl *sdr_ctrl,
				       unsigned int sdr_phy_reg);
extern int sdram_calibration_full(struct socfpga_sdr *sdr);

#define STAGE0_MAGIC             0x44524454U /* "DRDT" / DDR test */
#define REPORT_MAGIC             0x44525054U /* "DRPT" */
#define REPORT_VERSION           1U

#define DDR_BYTES                0x40000000U
#define REPORT_ADDRESS           0x00101000U
#define TEST_ADDRESS             0x00200000U
#define SAMPLE_STRIDE            0x00100000U
#define WINDOW_BYTES             0x00010000U

#define GPU_CSR_BASE             0xff200000U
#define GPU_HW_ID                0x56475832U /* "VGX2" */
#define GPU_ABI_VERSION          0x00020000U
#define GPU_DMA_TEST_ADDRESS     0x10000000U
#define GPU_DMA_TEST_BEATS       4U
#define GPU_COMMAND_RING_ADDRESS 0x02000000U
#define GPU_COMMAND_RING_BYTES   0x00000100U
#define GPU_SCENE_RING_BYTES     0x00400000U

#define GPU_REG_HW_ID            0x00U
#define GPU_REG_ABI_VERSION      0x01U
#define GPU_REG_STATUS           0x03U
#define GPU_REG_FAULT_CODE       0x05U
#define GPU_REG_FAULT_ADDRESS    0x06U
#define GPU_REG_RING_BASE        0x08U
#define GPU_REG_RING_SIZE        0x09U
#define GPU_REG_RING_HEAD        0x0aU
#define GPU_REG_RING_TAIL        0x0bU
#define GPU_REG_DOORBELL         0x0cU
#define GPU_REG_DMA_ADDRESS      0x20U
#define GPU_REG_DMA_BEATS        0x21U
#define GPU_REG_DMA_PATTERN0     0x22U
#define GPU_REG_DMA_PATTERN1     0x23U
#define GPU_REG_DMA_PATTERN2     0x24U
#define GPU_REG_DMA_PATTERN3     0x25U
#define GPU_REG_DMA_CONTROL      0x26U
#define GPU_REG_DMA_COMPLETED    0x27U
#define GPU_REG_DEBUG_ADDRESS    0x30U
#define GPU_REG_DEBUG_COLOR      0x31U
#define GPU_REG_DEBUG_DEPTH      0x32U
#define GPU_REG_RASTER_PIXELS    0x33U
#define GPU_REG_TILE_GEOMETRY    0x3aU

#define CHANNEL_DISPLAY_BASE     0xff200000U
#define CHANNEL_ADC_BASE         0xff201000U
#define CHANNEL_ACCEL_BASE       0xff202000U
#define CHANNEL_MODEL_BASE       0xff203000U
#define CHANNEL_DISPLAY_ID       0x44324431U
#define CHANNEL_ADC_ID           0x41447932U
#define CHANNEL_ACCEL_ID         0x55415631U
#define CHANNEL_MODEL_ID         0x4d4f4431U
#define CHANNEL_FB_BASE          0x20000000U

/* Cyclone V L3 REMAP and NIC-301 security registers are write-only.  Keep the
 * values written in the report and prove the route later with real PL reads. */
#define L3_REMAP_VALUE                    0x00000019U
#define NIC301_LWHPS2FPGA_SECURITY        0xff800020U
#define NIC301_HPS2FPGA_SECURITY          0xff800090U

enum stage0_status {
	STATUS_ENTERED              = 0x00000001U,
	STATUS_CLOCKS_READY         = 0x00000002U,
	STATUS_IO_READY             = 0x00000003U,
	STATUS_DDR_MMR_READY        = 0x00000004U,
	STATUS_DDR_CALIBRATED       = 0x00000005U,
	STATUS_DATA_BUS_PASS        = 0x00000006U,
	STATUS_ADDRESS_BUS_PASS     = 0x00000007U,
	STATUS_SAMPLES_PASS         = 0x00000008U,
	STATUS_WINDOWS_PASS         = 0x00000009U,
	STATUS_BRIDGES_READY        = 0x0000000aU,
	STATUS_GPU_CSR_PASS         = 0x0000000bU,
	STATUS_GPU_DMA_PASS         = 0x0000000cU,
	STATUS_GPU_RASTER_PASS      = 0x0000000dU,
	STATUS_ALL_PASS             = 0x600d600dU,
	STATUS_CLOCK_FAIL           = 0xe0010001U,
	STATUS_IOCSR_FAIL           = 0xe0010002U,
	STATUS_DDR_MMR_FAIL         = 0xe0010003U,
	STATUS_DDR_CALIB_FAIL       = 0xe0010004U,
	STATUS_DATA_BUS_FAIL        = 0xe0020001U,
	STATUS_ADDRESS_BUS_FAIL     = 0xe0020002U,
	STATUS_SAMPLES_FAIL         = 0xe0020003U,
	STATUS_WINDOWS_FAIL         = 0xe0020004U,
	STATUS_BRIDGE_RELEASE_FAIL  = 0xe0020005U,
	STATUS_GPU_ID_FAIL          = 0xe0030001U,
	STATUS_GPU_ABI_FAIL         = 0xe0030002U,
	STATUS_GPU_DMA_TIMEOUT      = 0xe0030003U,
	STATUS_GPU_DMA_FAULT        = 0xe0030004U,
	STATUS_GPU_DMA_DATA_FAIL    = 0xe0030005U,
	STATUS_GPU_COMMAND_TIMEOUT  = 0xe0030006U,
	STATUS_GPU_COMMAND_FAULT    = 0xe0030007U,
	STATUS_GPU_RASTER_DATA_FAIL = 0xe0030008U,
};

struct ddr_test_report {
	u32 magic;
	u32 version;
	u32 status;
	u32 detail;
	u32 fail_address;
	u32 expected;
	u32 actual;
	u32 checks_completed;
	u32 ddr_bytes;
	u32 reserved[7];
};

static struct socfpga_system_manager * const sysmgr =
	(struct socfpga_system_manager *)SOCFPGA_SYSMGR_ADDRESS;

static struct socfpga_reset_manager * const reset_manager =
	(struct socfpga_reset_manager *)SOCFPGA_RSTMGR_ADDRESS;

static struct socfpga_fpga_manager * const fpga_manager =
	(struct socfpga_fpga_manager *)SOCFPGA_FPGAMGRREGS_ADDRESS;

static struct socfpga_sdr_ctrl * const sdr_ctrl =
	(struct socfpga_sdr_ctrl *)SDR_CTRLGRP_ADDRESS;

static volatile struct ddr_test_report * const report =
	(volatile struct ddr_test_report *)REPORT_ADDRESS;

static void mailbox(u32 status, u32 detail)
{
	writel(STAGE0_MAGIC, &sysmgr->iswgrp_handoff[5]);
	writel(status, &sysmgr->iswgrp_handoff[6]);
	writel(detail, &sysmgr->iswgrp_handoff[7]);
}

static __noreturn void stop_forever(void)
{
	for (;;)
		asm volatile("wfi");
}

static __noreturn void fail(u32 status, u32 address, u32 expected,
			    u32 actual)
{
	report->status = status;
	report->detail = address;
	report->fail_address = address;
	report->expected = expected;
	report->actual = actual;
	mailbox(status, address);
	stop_forever();
}

static void report_init(void)
{
	u32 i;

	for (i = 0; i < ARRAY_SIZE(report->reserved); ++i)
		report->reserved[i] = 0;
	report->magic = REPORT_MAGIC;
	report->version = REPORT_VERSION;
	report->status = STATUS_DDR_CALIBRATED;
	report->detail = 0;
	report->fail_address = 0;
	report->expected = 0;
	report->actual = 0;
	report->checks_completed = 0;
	report->ddr_bytes = DDR_BYTES;
}

static void release_and_verify_bridges(void)
{
	u32 ready;
	u32 mode;
	u32 init_done;
	u32 bridge_reset;

	ready = fpgamgr_test_fpga_ready();
	mode = fpgamgr_get_mode();
	init_done = readl(&fpga_manager->gpio_ext_porta);
	report->reserved[0] = ready;
	report->reserved[1] = mode;
	report->reserved[2] = init_done;
	if (!ready)
		fail(STATUS_BRIDGE_RELEASE_FAIL, SOCFPGA_FPGAMGRREGS_ADDRESS,
		     FPGAMGRREGS_MODE_USERMODE, mode);

	socfpga_bridges_reset(0);
	writel(1U, NIC301_LWHPS2FPGA_SECURITY);
	writel(1U, NIC301_HPS2FPGA_SECURITY);
	writel(L3_REMAP_VALUE, SOCFPGA_L3REGS_ADDRESS);
	asm volatile("dsb\nisb" ::: "memory");
	bridge_reset = readl(&reset_manager->brg_mod_reset);
	report->reserved[3] = bridge_reset;
	report->reserved[4] = L3_REMAP_VALUE;
	report->reserved[5] = 1U;
	report->reserved[6] = 1U;

	if (bridge_reset & 0x7U)
		fail(STATUS_BRIDGE_RELEASE_FAIL,
		     (u32)&reset_manager->brg_mod_reset, 0, bridge_reset);
}

static void test_data_bus(void)
{
	volatile u32 *word = (volatile u32 *)TEST_ADDRESS;
	u32 pattern;

	for (pattern = 1; pattern != 0; pattern <<= 1) {
		*word = pattern;
		if (*word != pattern)
			fail(STATUS_DATA_BUS_FAIL, TEST_ADDRESS, pattern, *word);
		report->checks_completed++;
	}
	mailbox(STATUS_DATA_BUS_PASS, report->checks_completed);
}

/* Explicit ARM loads/stores permit testing DDR address zero without invoking
 * the C abstract machine's undefined null-pointer dereference semantics. */
static void ddr_write_word(u32 address, u32 value)
{
	asm volatile("str %1, [%0]" : : "r" (address), "r" (value) : "memory");
}

static u32 ddr_read_word(u32 address)
{
	u32 value;

	asm volatile("ldr %0, [%1]" : "=r" (value) : "r" (address) : "memory");
	return value;
}

static void test_address_bus(void)
{
	u32 offset;
	u32 other;
	u32 actual;
	const u32 base_pattern = 0xaaaaaaaaU;
	const u32 test_pattern = 0x55555555U;

	ddr_write_word(0, base_pattern);
	for (offset = sizeof(u32); offset < (DDR_BYTES >> 1); offset <<= 1)
		ddr_write_word(offset, base_pattern);

	for (offset = sizeof(u32); offset < (DDR_BYTES >> 1); offset <<= 1) {
		ddr_write_word(offset, test_pattern);
		actual = ddr_read_word(0);
		if (actual != base_pattern)
			fail(STATUS_ADDRESS_BUS_FAIL, 0, base_pattern, actual);
		actual = ddr_read_word(offset);
		if (actual != test_pattern)
			fail(STATUS_ADDRESS_BUS_FAIL, offset,
			     test_pattern, actual);
		for (other = sizeof(u32); other < (DDR_BYTES >> 1);
		     other <<= 1) {
			if (other == offset)
				continue;
			actual = ddr_read_word(other);
			if (actual != base_pattern)
				fail(STATUS_ADDRESS_BUS_FAIL, other,
				     base_pattern, actual);
			report->checks_completed++;
		}
		ddr_write_word(offset, base_pattern);
		report->checks_completed++;
	}
	mailbox(STATUS_ADDRESS_BUS_PASS, report->checks_completed);
}

static u32 sample_pattern(u32 address)
{
	u32 x = address ^ 0x9e3779b9U;

	x ^= x << 13;
	x ^= x >> 17;
	x ^= x << 5;
	return x;
}

static void test_samples(void)
{
	u32 address;

	for (address = TEST_ADDRESS; address < DDR_BYTES;
	     address += SAMPLE_STRIDE)
		*(volatile u32 *)address = sample_pattern(address);

	for (address = TEST_ADDRESS; address < DDR_BYTES;
	     address += SAMPLE_STRIDE) {
		u32 expected = sample_pattern(address);
		u32 actual = *(volatile u32 *)address;

		if (actual != expected)
			fail(STATUS_SAMPLES_FAIL, address, expected, actual);
		report->checks_completed++;
	}
	mailbox(STATUS_SAMPLES_PASS, report->checks_completed);
}

static void test_window(u32 start, u32 salt)
{
	u32 address;

	for (address = start; address < start + WINDOW_BYTES;
	     address += sizeof(u32))
		*(volatile u32 *)address = sample_pattern(address ^ salt);

	for (address = start; address < start + WINDOW_BYTES;
	     address += sizeof(u32)) {
		u32 expected = sample_pattern(address ^ salt);
		u32 actual = *(volatile u32 *)address;

		if (actual != expected)
			fail(STATUS_WINDOWS_FAIL, address, expected, actual);
		report->checks_completed++;
	}
}

static void gpu_csr_write(u32 word_offset, u32 value)
{
	writel(value, GPU_CSR_BASE + (word_offset << 2));
}

static u32 gpu_csr_read(u32 word_offset)
{
	return readl(GPU_CSR_BASE + (word_offset << 2));
}

static void test_gpu_bridge_and_dma(void)
{
	static const u32 pattern[4] = {
		0x01234567U, 0x89abcdefU, 0x55aa33ccU, 0xc001d00dU
	};
	u32 beat;
	u32 lane;
	u32 timeout;
	u32 actual;

	/* The DDR MMR init applied the fresh 0x133 FPGA-port handoff while
	 * the configured FPGA was ready. Release all three bridges and install
	 * the H2F/LWH2F mappings only after DDR is known-good. */
	release_and_verify_bridges();
	mailbox(STATUS_BRIDGES_READY, 0);

	actual = gpu_csr_read(GPU_REG_HW_ID);
	if (actual != GPU_HW_ID)
		fail(STATUS_GPU_ID_FAIL, GPU_CSR_BASE, GPU_HW_ID, actual);
	actual = gpu_csr_read(GPU_REG_ABI_VERSION);
	if (actual != GPU_ABI_VERSION)
		fail(STATUS_GPU_ABI_FAIL, GPU_CSR_BASE + 4,
		     GPU_ABI_VERSION, actual);
	actual = gpu_csr_read(GPU_REG_TILE_GEOMETRY);
	if (actual != 0x006000a0U)
		fail(STATUS_GPU_ABI_FAIL,
		     GPU_CSR_BASE + (GPU_REG_TILE_GEOMETRY << 2),
		     0x006000a0U, actual);
	mailbox(STATUS_GPU_CSR_PASS, GPU_HW_ID);

	for (beat = 0; beat < GPU_DMA_TEST_BEATS; ++beat)
		for (lane = 0; lane < 4; ++lane)
			ddr_write_word(GPU_DMA_TEST_ADDRESS + beat * 16 + lane * 4,
				       0xdeadbeefU);

	gpu_csr_write(GPU_REG_DMA_ADDRESS, GPU_DMA_TEST_ADDRESS);
	gpu_csr_write(GPU_REG_DMA_BEATS, GPU_DMA_TEST_BEATS);
	gpu_csr_write(GPU_REG_DMA_PATTERN0, pattern[0]);
	gpu_csr_write(GPU_REG_DMA_PATTERN1, pattern[1]);
	gpu_csr_write(GPU_REG_DMA_PATTERN2, pattern[2]);
	gpu_csr_write(GPU_REG_DMA_PATTERN3, pattern[3]);
	gpu_csr_write(GPU_REG_DMA_CONTROL, 1);

	for (timeout = 0; timeout < 1000000U; ++timeout) {
		actual = gpu_csr_read(GPU_REG_STATUS);
		if (actual & 1U)
			break;
	}
	if (timeout == 1000000U)
		fail(STATUS_GPU_DMA_TIMEOUT, GPU_CSR_BASE,
		     1U, gpu_csr_read(GPU_REG_STATUS));
	if (gpu_csr_read(GPU_REG_FAULT_CODE) != 0)
		fail(STATUS_GPU_DMA_FAULT,
		     gpu_csr_read(GPU_REG_FAULT_ADDRESS), 0,
		     gpu_csr_read(GPU_REG_FAULT_CODE));
	actual = gpu_csr_read(GPU_REG_DMA_COMPLETED);
	if (actual != GPU_DMA_TEST_BEATS)
		fail(STATUS_GPU_DMA_TIMEOUT, GPU_CSR_BASE,
		     GPU_DMA_TEST_BEATS, actual);

	for (beat = 0; beat < GPU_DMA_TEST_BEATS; ++beat) {
		for (lane = 0; lane < 4; ++lane) {
			u32 address = GPU_DMA_TEST_ADDRESS + beat * 16 + lane * 4;

			actual = ddr_read_word(address);
			if (actual != pattern[lane])
				fail(STATUS_GPU_DMA_DATA_FAIL, address,
				     pattern[lane], actual);
			report->checks_completed++;
		}
	}
	mailbox(STATUS_GPU_DMA_PASS, report->checks_completed);
}

static u32 gpu_debug_read(u32 word_offset, u32 pixel_address)
{
	u32 value;
	u32 settle;

	gpu_csr_write(GPU_REG_DEBUG_ADDRESS, pixel_address);
	/* The inferred block RAM debug port is synchronous.  More than one CSR
	 * round trip also makes this independent of LWH2F bridge latency. */
	for (settle = 0; settle < 16; ++settle)
		value = gpu_csr_read(word_offset);
	return value & 0xffffU;
}

static void test_gpu_command_and_raster(void)
{
	volatile u32 *ring = (volatile u32 *)GPU_COMMAND_RING_ADDRESS;
	u32 timeout;
	u32 actual;
	u32 inside_color;
	u32 inside_depth;
	u32 outside_color;
	u32 outside_depth;
	u32 rect_color;
	u32 column_color;
	u32 span_color;

	/* CLEAR: RGB565 blue, far depth. */
	ring[0] = 0x00010003U;
	ring[1] = 0xffff001fU;
	ring[2] = 0;
	ring[3] = 0;

	/* TRIANGLE: (10,10), (30,10), (10,30), constant Z=0x1000,
	 * RGB565 red.  Header length is expressed in 16-byte beats. */
	ring[4] = 0x00020020U;
	ring[5] = 0x000a000aU;
	ring[6] = 0x000a001eU;
	ring[7] = 0x001e000aU;
	ring[8] = 0x10000000U;
	ring[9] = 0;
	ring[10] = 0;
	ring[11] = 0x0000f800U;

	/* Doom-friendly flat primitives, all with an explicit constant depth. */
	ring[12] = 0x00010021U; /* RECT (50,10)..(55,15), green */
	ring[13] = 0x000a0032U;
	ring[14] = 0x000f0037U;
	ring[15] = 0x080007e0U;
	ring[16] = 0x00010022U; /* COLUMN x=60, y=20..25, yellow */
	ring[17] = 0x0014003cU;
	ring[18] = 0x00190000U;
	ring[19] = 0x0700ffe0U;
	ring[20] = 0x00010023U; /* SPAN y=30, x=70..75, magenta */
	ring[21] = 0x001e0046U;
	ring[22] = 0x0000004bU;
	ring[23] = 0x0600f81fU;

	gpu_csr_write(GPU_REG_RING_BASE, GPU_COMMAND_RING_ADDRESS);
	gpu_csr_write(GPU_REG_RING_SIZE, GPU_COMMAND_RING_BYTES);
	gpu_csr_write(GPU_REG_RING_TAIL, 96U);
	gpu_csr_write(GPU_REG_DOORBELL, 1U);

	for (timeout = 0; timeout < 10000000U; ++timeout) {
		actual = gpu_csr_read(GPU_REG_RING_HEAD);
		if (actual == 96U)
			break;
	}
	if (timeout == 10000000U)
		fail(STATUS_GPU_COMMAND_TIMEOUT, GPU_CSR_BASE,
		     96U, gpu_csr_read(GPU_REG_RING_HEAD));
	if (gpu_csr_read(GPU_REG_FAULT_CODE) != 0)
		fail(STATUS_GPU_COMMAND_FAULT,
		     gpu_csr_read(GPU_REG_FAULT_ADDRESS), 0,
		     gpu_csr_read(GPU_REG_FAULT_CODE));

	/* Head advances when the rasterizer accepts the triangle.  Give the
	 * pipelined bounding-box walk ample time to finish before probing RAM. */
	for (timeout = 0; timeout < 1000000U; ++timeout)
		asm volatile("nop");

	inside_color = gpu_debug_read(GPU_REG_DEBUG_COLOR, 12U * 160U + 12U);
	inside_depth = gpu_debug_read(GPU_REG_DEBUG_DEPTH, 12U * 160U + 12U);
	outside_color = gpu_debug_read(GPU_REG_DEBUG_COLOR, 40U * 160U + 40U);
	outside_depth = gpu_debug_read(GPU_REG_DEBUG_DEPTH, 40U * 160U + 40U);
	rect_color = gpu_debug_read(GPU_REG_DEBUG_COLOR, 12U * 160U + 52U);
	column_color = gpu_debug_read(GPU_REG_DEBUG_COLOR, 22U * 160U + 60U);
	span_color = gpu_debug_read(GPU_REG_DEBUG_COLOR, 30U * 160U + 72U);

	report->reserved[0] = gpu_csr_read(GPU_REG_RING_HEAD);
	report->reserved[1] = gpu_csr_read(GPU_REG_RASTER_PIXELS);
	report->reserved[2] = inside_color;
	report->reserved[3] = inside_depth;
	report->reserved[4] = outside_color;
	report->reserved[5] = outside_depth;
	report->reserved[6] = rect_color;

	if (inside_color != 0xf800U)
		fail(STATUS_GPU_RASTER_DATA_FAIL, 12U * 160U + 12U,
		     0xf800U, inside_color);
	if (inside_depth != 0x1000U)
		fail(STATUS_GPU_RASTER_DATA_FAIL, 12U * 160U + 12U,
		     0x1000U, inside_depth);
	if (outside_color != 0x001fU)
		fail(STATUS_GPU_RASTER_DATA_FAIL, 40U * 160U + 40U,
		     0x001fU, outside_color);
	if (outside_depth != 0xffffU)
		fail(STATUS_GPU_RASTER_DATA_FAIL, 40U * 160U + 40U,
		     0xffffU, outside_depth);
	if (rect_color != 0x07e0U)
		fail(STATUS_GPU_RASTER_DATA_FAIL, 12U * 160U + 52U,
		     0x07e0U, rect_color);
	if (column_color != 0xffe0U)
		fail(STATUS_GPU_RASTER_DATA_FAIL, 22U * 160U + 60U,
		     0xffe0U, column_color);
	if (span_color != 0xf81fU)
		fail(STATUS_GPU_RASTER_DATA_FAIL, 30U * 160U + 72U,
		     0xf81fU, span_color);

	report->checks_completed += 7;
	mailbox(STATUS_GPU_RASTER_PASS, report->checks_completed);
}

/* The stage0 self-test above proves exact color/depth values first.  This
 * second batch is deliberately data-driven: ARM writes only commands in DDR
 * and PL renders the complete display, so future scenes do not require a new
 * SOF. */
static volatile u32 *scene_ring;
static u32 scene_word;

static u32 pack_xy(int x, int y)
{
	return ((u32)(y & 0xffff) << 16) | (u32)(x & 0xffff);
}

static void scene_triangle(int x0, int y0, int x1, int y1,
			   int x2, int y2, u16 depth, u16 color)
{
	scene_ring[scene_word++] = 0x00020020U;
	scene_ring[scene_word++] = pack_xy(x0, y0);
	scene_ring[scene_word++] = pack_xy(x1, y1);
	scene_ring[scene_word++] = pack_xy(x2, y2);
	scene_ring[scene_word++] = (u32)depth << 16;
	scene_ring[scene_word++] = 0;
	scene_ring[scene_word++] = 0;
	scene_ring[scene_word++] = color;
}

static void scene_quad(int x0, int y0, int x1, int y1,
		       int x2, int y2, int x3, int y3,
		       u16 depth, u16 color)
{
	scene_triangle(x0, y0, x1, y1, x2, y2, depth, color);
	scene_triangle(x0, y0, x2, y2, x3, y3, depth, color);
}

static void render_voxel_demo(void)
{
	u32 tail;
	u32 timeout;

	scene_ring = (volatile u32 *)GPU_COMMAND_RING_ADDRESS;
	/* Continue after the 96-byte gate batch, whose head has already committed. */
	scene_word = 24;

	/* Full-screen daylight clear. */
	scene_ring[scene_word++] = 0x00010003U;
	scene_ring[scene_word++] = 0xffff5d9fU;
	scene_ring[scene_word++] = 0;
	scene_ring[scene_word++] = 0;

	/* Clouds and distant block mountains. */
	scene_quad(18, 20, 82, 20, 82, 35, 18, 35, 0x7000, 0xffff);
	scene_quad(48, 14, 104, 14, 104, 31, 48, 31, 0x7000, 0xffff);
	scene_quad(236, 26, 298, 26, 298, 40, 236, 40, 0x7000, 0xef7d);
	scene_triangle(0, 130, 62, 66, 130, 130, 0x6500, 0x6b4d);
	scene_triangle(72, 130, 158, 48, 235, 130, 0x6400, 0x738e);
	scene_triangle(185, 130, 263, 70, 319, 130, 0x6600, 0x632c);

	/* Perspective grass plane, subtle bands, and a widening dirt road. */
	scene_quad(0, 127, 319, 127, 319, 239, 0, 239,
		   0x5000, 0x4d45);
	scene_quad(0, 151, 319, 151, 319, 158, 0, 158,
		   0x4f00, 0x5545);
	scene_quad(0, 193, 319, 193, 319, 203, 0, 203,
		   0x4e00, 0x45a4);
	scene_quad(148, 127, 171, 127, 238, 239, 74, 239,
		   0x3800, 0xb4eb);
	scene_quad(153, 127, 166, 127, 194, 239, 119, 239,
		   0x3700, 0xd5ad);

	/* A block-built tree: trunk, three stepped leaf masses and highlights. */
	scene_quad(53, 104, 75, 104, 75, 190, 53, 190,
		   0x2500, 0x8a83);
	scene_quad(22, 67, 103, 67, 103, 119, 22, 119,
		   0x2200, 0x1bc4);
	scene_quad(34, 51, 91, 51, 91, 83, 34, 83,
		   0x2100, 0x2445);
	scene_quad(12, 83, 112, 83, 112, 105, 12, 105,
		   0x2300, 0x13a3);
	scene_quad(35, 58, 60, 58, 60, 72, 35, 72,
		   0x2000, 0x4e07);

	/* House front, receding side, roof, door and emissive-looking windows. */
	scene_quad(188, 103, 276, 103, 276, 194, 188, 194,
		   0x2400, 0xa406);
	scene_quad(276, 103, 310, 88, 310, 177, 276, 194,
		   0x2700, 0x7b04);
	scene_triangle(177, 103, 232, 57, 288, 103,
		       0x2000, 0xa986);
	scene_triangle(232, 57, 299, 72, 288, 103,
		       0x2300, 0x7904);
	scene_quad(220, 145, 246, 145, 246, 194, 220, 194,
		   0x1900, 0x49e3);
	scene_quad(199, 122, 218, 122, 218, 145, 199, 145,
		   0x1800, 0xff36);
	scene_quad(251, 122, 269, 122, 269, 145, 251, 145,
		   0x1800, 0xff36);
	scene_quad(234, 166, 240, 166, 240, 172, 234, 172,
		   0x1700, 0xffdf);

	/* Foreground voxel blocks with individually lit top/front/side faces. */
	scene_quad(91, 184, 139, 184, 139, 224, 91, 224,
		   0x1200, 0x5c65);
	scene_quad(91, 184, 113, 169, 160, 169, 139, 184,
		   0x1000, 0x9e48);
	scene_quad(139, 184, 160, 169, 160, 207, 139, 224,
		   0x1400, 0x3b84);
	scene_quad(109, 151, 143, 151, 143, 181, 109, 181,
		   0x0e00, 0x8528);
	scene_quad(109, 151, 125, 140, 158, 140, 143, 151,
		   0x0c00, 0xc6ac);
	scene_quad(143, 151, 158, 140, 158, 169, 143, 181,
		   0x1000, 0x63e7);

	tail = scene_word * sizeof(u32);
	gpu_csr_write(GPU_REG_RING_SIZE, GPU_SCENE_RING_BYTES);
	gpu_csr_write(GPU_REG_RING_TAIL, tail);
	gpu_csr_write(GPU_REG_DOORBELL, 1U);
	/* Head reaches tail only after every earlier primitive has completed and
	 * the final primitive has been accepted by the rasterizer. */
	for (timeout = 0; timeout < 50000000U; ++timeout)
		if (gpu_csr_read(GPU_REG_RING_HEAD) == tail)
			break;
}

static void test_channel_bridges(void)
{
	u32 display_id;
	u32 adc_id;
	u32 accel_id;
	u32 model_id;
	u32 frame_before;
	u32 frame_after;
	u32 timeout;
	volatile u32 *fb = (volatile u32 *)CHANNEL_FB_BASE;

	/* DDR is calibrated before exposing any fabric master to it. */
	socfpga_bridges_reset(0);
	mailbox(STATUS_BRIDGES_READY, 0);

	display_id = readl(CHANNEL_DISPLAY_BASE);
	adc_id = readl(CHANNEL_ADC_BASE);
	accel_id = readl(CHANNEL_ACCEL_BASE);
	model_id = readl(CHANNEL_MODEL_BASE);
	if (display_id != CHANNEL_DISPLAY_ID)
		fail(STATUS_GPU_ID_FAIL, CHANNEL_DISPLAY_BASE,
		     CHANNEL_DISPLAY_ID, display_id);
	if (adc_id != CHANNEL_ADC_ID)
		fail(STATUS_GPU_ID_FAIL, CHANNEL_ADC_BASE,
		     CHANNEL_ADC_ID, adc_id);
	if (accel_id != CHANNEL_ACCEL_ID)
		fail(STATUS_GPU_ID_FAIL, CHANNEL_ACCEL_BASE,
		     CHANNEL_ACCEL_ID, accel_id);
	if (model_id != CHANNEL_MODEL_ID)
		fail(STATUS_GPU_ID_FAIL, CHANNEL_MODEL_BASE,
		     CHANNEL_MODEL_ID, model_id);

	/* A visible cyan/blue stripe also gives the scanout deterministic data. */
	for (timeout = 0; timeout < 640U * 32U / 2U; ++timeout)
		fb[timeout] = (timeout & 1U) ? 0x07ff001fU : 0x001f07ffU;

	writel(CHANNEL_FB_BASE, CHANNEL_DISPLAY_BASE + 8U);
	writel(1U, CHANNEL_DISPLAY_BASE + 4U);
	frame_before = readl(CHANNEL_DISPLAY_BASE + 28U);
	for (timeout = 0; timeout < 10000000U; ++timeout) {
		frame_after = readl(CHANNEL_DISPLAY_BASE + 28U);
		if (frame_after > frame_before)
			break;
	}
	if (timeout == 10000000U)
		fail(STATUS_GPU_DMA_TIMEOUT, CHANNEL_DISPLAY_BASE + 28U,
		     frame_before + 1U, frame_after);

	report->reserved[0] = display_id;
	report->reserved[1] = adc_id;
	report->reserved[2] = accel_id;
	report->reserved[3] = model_id;
	report->reserved[4] = frame_before;
	report->reserved[5] = frame_after;
	report->checks_completed += 5U;
	mailbox(STATUS_GPU_CSR_PASS, report->checks_completed);
}

u32 spl_boot_device(void)
{
	/* Unreachable: board_init_f() deliberately never returns. */
	return BOOT_DEVICE_RAM;
}

void board_init_f(ulong dummy)
{
	const struct cm_config *cm_default_cfg = cm_get_default_config();
	unsigned long reg;
	int ret;

	mailbox(STATUS_ENTERED, 0);

	/* Clear power-on OCRAM ECC flags before touching more stack/data. */
	reg = readl(&sysmgr->eccgrp_ocram);
	if (reg & SYSMGR_ECC_OCRAM_SERR)
		writel(SYSMGR_ECC_OCRAM_SERR | SYSMGR_ECC_OCRAM_EN,
		       &sysmgr->eccgrp_ocram);
	if (reg & SYSMGR_ECC_OCRAM_DERR)
		writel(SYSMGR_ECC_OCRAM_DERR | SYSMGR_ECC_OCRAM_EN,
		       &sysmgr->eccgrp_ocram);

	socfpga_sdram_remap_zero();
	socfpga_pl310_clear();
	sys_mgr_frzctrl_freeze_req();
	/* Keep the second Cortex-A9 from touching DDR during the destructive test. */
	socfpga_per_reset(RSTMGR_DEFINE(0, CPU1_RESET), 1);
	socfpga_per_reset_all();
	/* Unlike a bootloader, this test has no reason to preserve an armed WDT. */
	socfpga_per_reset(SOCFPGA_RESET(L4WD0), 1);
	socfpga_bridges_reset(1);

	socfpga_per_reset(SOCFPGA_RESET(OSC1TIMER0), 0);
	timer_init();
	ret = cm_basic_init(cm_default_cfg);
	if (ret) {
		mailbox(STATUS_CLOCK_FAIL, (u32)ret);
		stop_forever();
	}
	mailbox(STATUS_CLOCKS_READY, 0);

	sysmgr_config_warmrstcfgio(1);
	ret = scan_mgr_configure_iocsr();
	if (ret) {
		mailbox(STATUS_IOCSR_FAIL, (u32)ret);
		stop_forever();
	}
	sysmgr_config_warmrstcfgio(0);

	sysmgr_config_warmrstcfgio(1);
	sysmgr_pinmux_init();
	sysmgr_config_warmrstcfgio(0);
	/* DE1-SoC routes the KSZ9021 through HPS EMAC1 dedicated RGMII pins.
	 * The GPU-only QTS originally left this peripheral clocked at its
	 * disabled divider and held in reset, which made every prior network
	 * test impossible regardless of the configured IP address. */
	clrsetbits_le32(&sysmgr->emacgrp_ctrl,
		       SYSMGR_EMACGRP_CTRL_PHYSEL_MASK
		       << SYSMGR_EMACGRP_CTRL_PHYSEL1_LSB,
		       SYSMGR_EMACGRP_CTRL_PHYSEL_ENUM_RGMII
		       << SYSMGR_EMACGRP_CTRL_PHYSEL1_LSB);
	socfpga_per_reset(RSTMGR_EMAC1, 0);
	socfpga_bridges_set_handoff_regs(true, true, true);
	sys_mgr_frzctrl_thaw_req();
	mailbox(STATUS_IO_READY, 0);

	/* The SDR reset is normally released by U-Boot driver model. */
	socfpga_per_reset(SOCFPGA_RESET(SDR), 0);
	ret = sdram_mmr_init_full(
		(struct socfpga_sdr_ctrl *)SDR_CTRLGRP_ADDRESS, 0xffffffffU);
	if (ret) {
		mailbox(STATUS_DDR_MMR_FAIL, (u32)ret);
		stop_forever();
	}
	mailbox(STATUS_DDR_MMR_READY, 0);

	/* Altera's Gen5 calibration API returns non-zero on success. */
	ret = sdram_calibration_full(
		(struct socfpga_sdr *)SOCFPGA_SDR_ADDRESS);
	if (!ret) {
		mailbox(STATUS_DDR_CALIB_FAIL, 0);
		stop_forever();
	}
	mailbox(STATUS_DDR_CALIBRATED, (u32)ret);

	report_init();
	test_data_bus();
	test_address_bus();
	test_samples();
	test_window(TEST_ADDRESS, 0x13579bdfU);
	test_window(DDR_BYTES - WINDOW_BYTES, 0x2468ace0U);
	mailbox(STATUS_WINDOWS_PASS, report->checks_completed);
	/* Keep Stage0 recoverable over Cortex-A9 JTAG.  A non-completing LWH2F
	 * access leaves the core and MEM-AP wedged, so Stage0 only releases the
	 * bridges.  The runtime gate validates all four PL IDs and VGA progress
	 * after its image has been loaded into the proven DDR. */
	release_and_verify_bridges();
	mailbox(STATUS_BRIDGES_READY, report->checks_completed);

	report->status = STATUS_ALL_PASS;
	report->detail = report->checks_completed;
	mailbox(STATUS_ALL_PASS, report->checks_completed);
	stop_forever();
}
