// SPDX-License-Identifier: GPL-2.0+
/*
 * JTAG-launched DE1-SoC TF flasher stage0.
 *
 * Initializes the exact TF-boot HPS handoff (clock, IOCSR, pinmux and DDR),
 * then enters the Ethernet/MMC flasher. It never returns to SPL boot logic.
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
#include <dm/uclass.h>
#include <malloc.h>
#include <spl.h>

extern void tf_flasher_main(void);
struct socfpga_sdr;
extern int sdram_mmr_init_full(struct socfpga_sdr_ctrl *sdr_ctrl,
			      unsigned int sdr_phy_reg);
extern int sdram_calibration_full(struct socfpga_sdr *sdr);

#define MAILBOX_MAGIC 0x54464630U /* "TFF0" */

DECLARE_GLOBAL_DATA_PTR;

static struct socfpga_system_manager * const sysmgr =
	(struct socfpga_system_manager *)SOCFPGA_SYSMGR_ADDRESS;

static void status(u32 value, u32 detail)
{
	writel(MAILBOX_MAGIC, &sysmgr->iswgrp_handoff[5]);
	writel(value, &sysmgr->iswgrp_handoff[6]);
	writel(detail, &sysmgr->iswgrp_handoff[7]);
}

static __noreturn void stop(u32 error, u32 detail)
{
	status(error, detail);
	for (;;)
		asm volatile("wfi");
}

u32 spl_boot_device(void)
{
	return BOOT_DEVICE_RAM;
}

void board_init_f(ulong dummy)
{
	const struct cm_config *cm_default_cfg = cm_get_default_config();
	struct udevice *dev;
	unsigned long reg;
	int ret;

	status(0x00000001U, 0);

	/*
	 * This image must remain usable after the on-card preloader has been
	 * erased or partially replaced.  Perform the same cold HPS bring-up as
	 * the physically verified DDR stage0 instead of depending on any state
	 * left behind by the autonomous boot chain.
	 */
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
		stop(0xe1010001U, (u32)ret);
	status(0x00000002U, 0);

	sysmgr_config_warmrstcfgio(1);
	ret = scan_mgr_configure_iocsr();
	if (ret)
		stop(0xe1010002U, (u32)ret);
	sysmgr_config_warmrstcfgio(0);

	sysmgr_config_warmrstcfgio(1);
	sysmgr_pinmux_init();
	sysmgr_config_warmrstcfgio(0);
	clrsetbits_le32(&sysmgr->emacgrp_ctrl,
		       SYSMGR_EMACGRP_CTRL_PHYSEL_MASK
		       << SYSMGR_EMACGRP_CTRL_PHYSEL1_LSB,
		       SYSMGR_EMACGRP_CTRL_PHYSEL_ENUM_RGMII
		       << SYSMGR_EMACGRP_CTRL_PHYSEL1_LSB);
	socfpga_bridges_set_handoff_regs(true, true, true);
	sys_mgr_frzctrl_thaw_req();
	status(0x00000003U, 0);

	socfpga_per_reset(SOCFPGA_RESET(SDR), 0);
	ret = sdram_mmr_init_full(
		(struct socfpga_sdr_ctrl *)SDR_CTRLGRP_ADDRESS, 0xffffffffU);
	if (ret)
		stop(0xe1010003U, (u32)ret);
	status(0x00000004U, 0);

	/* The Gen5 calibration routine returns non-zero on success. */
	ret = sdram_calibration_full(
		(struct socfpga_sdr *)SOCFPGA_SDR_ADDRESS);
	if (!ret)
		stop(0xe1010004U, 0);
	status(0x00000005U, (u32)ret);

	ret = spl_early_init();
	if (ret)
		stop(0xe1000001U, (u32)ret);
	ret = uclass_get_device(UCLASS_RESET, 0, &dev);
	if (ret)
		stop(0xe1000002U, (u32)ret);
	spl_set_bd();

#if defined(CONFIG_SYS_SPL_MALLOC_START)
	mem_malloc_init(CONFIG_SYS_SPL_MALLOC_START,
			CONFIG_SYS_SPL_MALLOC_SIZE);
	gd->flags |= GD_FLG_FULL_MALLOC_INIT;
#endif
	ret = spl_init();
	if (ret)
		stop(0xe1000003U, (u32)ret);

	/* Driver-model setup may restore reset-controller defaults. */
	socfpga_per_reset(SOCFPGA_RESET(OSC1TIMER0), 0);
	socfpga_per_reset(SOCFPGA_RESET(SDMMC), 0);
	socfpga_per_reset(SOCFPGA_RESET(EMAC1), 0);
	socfpga_per_reset(SOCFPGA_RESET(L4WD0), 1);
	timer_init();

	status(0x00000010U, 0);
	tf_flasher_main();
	stop(0xe10000ffU, 0);
}
