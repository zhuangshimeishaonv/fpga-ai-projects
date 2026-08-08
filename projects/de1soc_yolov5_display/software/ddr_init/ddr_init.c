// SPDX-License-Identifier: GPL-2.0+
/*
 * JTAG-only Cyclone V HPS DDR initializer for the YOLOv5 display project.
 * It is loaded into on-chip OCRAM and never reads or writes removable media.
 */

#include <common.h>
#include <asm/io.h>
#include <asm/arch/reset_manager.h>
#include <asm/arch/system_manager.h>
#include <asm/arch/freeze_controller.h>
#include <asm/arch/clock_manager.h>
#include <asm/arch/misc.h>
#include <asm/arch/scan_manager.h>
#include <asm/arch/sdram.h>
#include <spl.h>

struct socfpga_sdr;

extern int sdram_mmr_init_full(struct socfpga_sdr_ctrl *sdr_ctrl,
			      unsigned int sdr_phy_reg);
extern int sdram_calibration_full(struct socfpga_sdr *sdr);

#define DDR_INIT_MAGIC       0x44445249U /* "DDRI" */
#define DDR_INIT_ENTERED     1U
#define DDR_INIT_CLOCKS      2U
#define DDR_INIT_IO          3U
#define DDR_INIT_MMR         4U
#define DDR_INIT_CALIBRATED  5U
#define DDR_INIT_PASS        0x600D600DU
#define DDR_INIT_FAIL_BASE   0xE1000000U
#define DDR_PROBE_ADDRESS    0x00200000U

static struct socfpga_system_manager * const sysmgr =
	(struct socfpga_system_manager *)SOCFPGA_SYSMGR_ADDRESS;

static void mailbox(u32 status, u32 detail)
{
	writel(DDR_INIT_MAGIC, &sysmgr->iswgrp_handoff[5]);
	writel(status, &sysmgr->iswgrp_handoff[6]);
	writel(detail, &sysmgr->iswgrp_handoff[7]);
}

static __noreturn void stop_forever(void)
{
	for (;;)
		asm volatile("wfi");
}

static __noreturn void fail(u32 stage, u32 detail)
{
	mailbox(DDR_INIT_FAIL_BASE | stage, detail);
	stop_forever();
}

u32 spl_boot_device(void)
{
	return BOOT_DEVICE_RAM;
}

void board_init_f(ulong dummy)
{
	const struct cm_config *cm_default_cfg = cm_get_default_config();
	volatile u32 *probe = (volatile u32 *)DDR_PROBE_ADDRESS;
	unsigned long reg;
	int ret;

	mailbox(DDR_INIT_ENTERED, 0);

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
	socfpga_per_reset(RSTMGR_DEFINE(0, CPU1_RESET), 1);
	socfpga_per_reset_all();
	socfpga_per_reset(SOCFPGA_RESET(L4WD0), 1);
	socfpga_bridges_reset(1);

	socfpga_per_reset(SOCFPGA_RESET(OSC1TIMER0), 0);
	timer_init();
	ret = cm_basic_init(cm_default_cfg);
	if (ret)
		fail(1U, (u32)ret);
	mailbox(DDR_INIT_CLOCKS, 0);

	sysmgr_config_warmrstcfgio(1);
	ret = scan_mgr_configure_iocsr();
	if (ret)
		fail(2U, (u32)ret);
	sysmgr_config_warmrstcfgio(0);

	sysmgr_config_warmrstcfgio(1);
	sysmgr_pinmux_init();
	sysmgr_config_warmrstcfgio(0);
	socfpga_bridges_set_handoff_regs(true, true, true);
	sys_mgr_frzctrl_thaw_req();
	mailbox(DDR_INIT_IO, 0);

	socfpga_per_reset(SOCFPGA_RESET(SDR), 0);
	ret = sdram_mmr_init_full(
		(struct socfpga_sdr_ctrl *)SDR_CTRLGRP_ADDRESS, 0xffffffffU);
	if (ret)
		fail(3U, (u32)ret);
	mailbox(DDR_INIT_MMR, 0);

	ret = sdram_calibration_full(
		(struct socfpga_sdr *)SOCFPGA_SDR_ADDRESS);
	if (!ret)
		fail(4U, 0);
	mailbox(DDR_INIT_CALIBRATED, (u32)ret);

	*probe = 0xA55A3CC3U;
	if (*probe != 0xA55A3CC3U)
		fail(5U, *probe);
	*probe = 0x5AA5C33CU;
	if (*probe != 0x5AA5C33CU)
		fail(6U, *probe);

	/* Expose both LWH2F CSR slaves and the FPGA-to-SDRAM ports only after
	 * SDRAM is calibrated and its controller handoff has been installed. */
	socfpga_bridges_reset(0);
	mailbox(DDR_INIT_PASS, DDR_PROBE_ADDRESS);
	stop_forever();
}
