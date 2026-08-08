#include <linux/init.h>
#include <linux/io.h>
#include <linux/module.h>

#define SOCFPGA_RSTMGR_BASE             0xffd05000
#define SOCFPGA_RSTMGR_BRGMODRST        0x1c
#define BRGMODRST_LWH2F_MASK            0x00000002

#define SOCFPGA_L3REGS_BASE             0xff800000
#define L3_REMAP_MPUZERO_MASK           0x00000001
#define L3_REMAP_LWH2F_MASK             0x00000010

static int __init de1soc_bridge_live_init(void)
{
	void __iomem *rstmgr;
	void __iomem *l3regs;
	u32 value;

	rstmgr = ioremap(SOCFPGA_RSTMGR_BASE, 0x100);
	if (!rstmgr)
		return -ENOMEM;

	l3regs = ioremap(SOCFPGA_L3REGS_BASE, 0x100);
	if (!l3regs) {
		iounmap(rstmgr);
		return -ENOMEM;
	}

	/* Match Altera's altera-hps2fpga driver: release reset, then remap. */
	value = readl(rstmgr + SOCFPGA_RSTMGR_BRGMODRST);
	value &= ~BRGMODRST_LWH2F_MASK;
	writel(value, rstmgr + SOCFPGA_RSTMGR_BRGMODRST);
	writel(L3_REMAP_MPUZERO_MASK | L3_REMAP_LWH2F_MASK, l3regs);
	mb();

	value = readl(rstmgr + SOCFPGA_RSTMGR_BRGMODRST);
	pr_info("de1soc_bridge_live: LWH2F enabled, BRGMODRST=0x%08x\n",
		value);

	iounmap(l3regs);
	iounmap(rstmgr);
	return 0;
}

static void __exit de1soc_bridge_live_exit(void)
{
	/* Keep the bridge enabled when the helper is unloaded. */
}

module_init(de1soc_bridge_live_init);
module_exit(de1soc_bridge_live_exit);

MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("DE1-SoC live LWHPS2FPGA bridge enable helper");
