// SPDX-License-Identifier: GPL-2.0
/*
 * Minimal production-oriented DE1-SoC DoomGPU platform driver.
 *
 * The kernel owns the DMA arena. Userspace can map only its data portion and
 * can submit commands only through a validating ioctl. Each validated command
 * is written as sixteen ordered 32-bit words to the backpressured DIRECT_CMD
 * CSR, so commands are never fetched from user-writable DDR.
 */

#include <linux/atomic.h>
#include <linux/delay.h>
#include <linux/dma-mapping.h>
#include <linux/fb.h>
#include <linux/fs.h>
#include <linux/interrupt.h>
#include <linux/io.h>
#include <linux/ioport.h>
#include <linux/jiffies.h>
#include <linux/kernel.h>
#include <linux/miscdevice.h>
#include <linux/mm.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/of.h>
#include <linux/platform_device.h>
#include <linux/poll.h>
#include <linux/slab.h>
#include <linux/spinlock.h>
#include <linux/uaccess.h>
#include <linux/wait.h>
#include <linux/workqueue.h>
#include <linux/vmalloc.h>
#include <asm/memory.h>
#include <asm/pgtable.h>

#include <linux/doomgpu.h>
#include <doomgpu_abi.h>

#define DOOMGPU_DRIVER_NAME          "de1soc-doomgpu"
#define DOOMGPU_MAX_SUBMIT_COMMANDS  1024u
#define DOOMGPU_MAX_WAIT_MS          60000u
#define DOOMGPU_IDLE_TIMEOUT_MS      100u
#define DOOMGPU_SCAN_FORMAT_INDEX8   0u
#define DOOMGPU_IRQ_ALL              (DOOMGPU_IRQ_FENCE | \
				      DOOMGPU_IRQ_VBLANK | \
				      DOOMGPU_IRQ_ERROR | \
				      DOOMGPU_IRQ_UNDERFLOW)
#define DOOMGPU_FB_REFRESH_HZ        30u
#define DOOMGPU_RESERVED_PHYS        0x3c000000u
#define DOOMGPU_RESERVED_BYTES       0x04000000u

static unsigned long doomgpu_reserved_phys;
module_param_named(arena_phys, doomgpu_reserved_phys, ulong, 0444);
MODULE_PARM_DESC(arena_phys,
	"base of the 32 MiB DoomGPU arena inside the 64 MiB FDT-reserved range");

struct doomgpu_device {
	struct device *dev;
	void __iomem *regs;
	int irq;

	void *arena_cpu;
	dma_addr_t arena_dma;
	u32 arena_bytes;
	bool arena_reserved;
	struct page **arena_pages;
	unsigned long arena_page_count;
	u32 features;

	struct miscdevice miscdev;
	struct fb_info *fb;
	struct delayed_work fb_refresh_work;
	u32 fb_fence;
	struct mutex lock;
	atomic_t opened;
	bool running;

	spinlock_t irq_lock;
	u32 pending_irq;
	wait_queue_head_t irq_wait;
};

static inline u32 doomgpu_read(struct doomgpu_device *d, u32 offset);
static inline void doomgpu_write(struct doomgpu_device *d, u32 offset,
				 u32 value);
static int doomgpu_reset_start_locked(struct doomgpu_device *d);

static void doomgpu_write_command(struct doomgpu_device *d,
				  const struct doomgpu_command *command)
{
	const u32 *words = (const u32 *)command;
	u32 word;

	for (word = 0; word < DOOMGPU_COMMAND_WORDS; ++word)
		iowrite32(words[word], d->regs + DOOMGPU_REG_DIRECT_CMD);
}

/*
 * fbdev clients update the coherent DDR front buffer directly.  Scanout uses
 * a dual-clock M10K mirror, deliberately isolated from raw DDR CDC.  Copy the
 * front image through the staging area and let DoomGPU write it back so every
 * byte is committed both to DDR and to the scanout mirror.  At 320x200x8 and
 * 30 Hz this costs only 1.92 MiB/s of payload bandwidth.
 */
static void doomgpu_fb_refresh_locked(struct doomgpu_device *d)
{
	struct doomgpu_command command;

	if (!d->running || !(d->features & DOOMGPU_FEATURE_COPY_RECT) ||
	    (doomgpu_read(d, DOOMGPU_REG_STATUS) &
	     (DOOMGPU_STATUS_BUSY | DOOMGPU_STATUS_HALTED)))
		return;

	memcpy((u8 *)d->arena_cpu + DOOMGPU_STAGING_OFFSET,
	       (u8 *)d->arena_cpu + DOOMGPU_FRONT_OFFSET,
	       DOOMGPU_FRAME_BYTES);
	wmb();
	memset(&command, 0, sizeof(command));
	command.opcode_flags = doomgpu_pack_opcode_flags(DOOMGPU_OP_COPY_RECT, 0);
	command.fence_id = ++d->fb_fence;
	command.src_offset = DOOMGPU_STAGING_OFFSET;
	command.wh = doomgpu_pack_wh(DOOMGPU_FRAME_WIDTH, DOOMGPU_FRAME_HEIGHT);
	command.src_stride = DOOMGPU_FRAME_WIDTH;
	doomgpu_write_command(d, &command);
}

static void doomgpu_fb_refresh_work(struct work_struct *work)
{
	struct doomgpu_device *d = container_of(work, struct doomgpu_device,
		fb_refresh_work.work);

	if (!atomic_read(&d->opened) && mutex_trylock(&d->lock)) {
		if (!d->running)
			doomgpu_reset_start_locked(d);
		doomgpu_fb_refresh_locked(d);
		mutex_unlock(&d->lock);
	}
	schedule_delayed_work(&d->fb_refresh_work,
		max_t(unsigned long, 1, HZ / DOOMGPU_FB_REFRESH_HZ));
}

static int doomgpu_fb_setcolreg(unsigned regno, unsigned red, unsigned green,
				unsigned blue, unsigned transp,
				struct fb_info *info)
{
	struct doomgpu_device *d = info->par;
	u32 rgb;

	if (regno >= 256)
		return -EINVAL;
	rgb = ((red >> 8) << 16) | ((green >> 8) << 8) | (blue >> 8);
	mutex_lock(&d->lock);
	doomgpu_write(d, DOOMGPU_REG_PALETTE_INDEX, regno);
	doomgpu_write(d, DOOMGPU_REG_PALETTE_DATA, rgb);
	mutex_unlock(&d->lock);
	return 0;
}

static int doomgpu_fb_mmap(struct fb_info *info, struct vm_area_struct *vma)
{
	struct doomgpu_device *d = info->par;
	unsigned long bytes = vma->vm_end - vma->vm_start;

	if (vma->vm_pgoff || !bytes || bytes > PAGE_ALIGN(DOOMGPU_FRAME_BYTES) ||
	    !(vma->vm_flags & VM_SHARED))
		return -EINVAL;
	if (d->arena_reserved) {
		unsigned long pfn = ((unsigned long)d->arena_dma +
			DOOMGPU_FRONT_OFFSET) >> PAGE_SHIFT;

		vma->vm_flags |= VM_IO | VM_DONTEXPAND | VM_DONTDUMP;
		vma->vm_page_prot = pgprot_noncached(vma->vm_page_prot);
		return remap_pfn_range(vma, vma->vm_start, pfn, bytes,
				       vma->vm_page_prot);
	}
	vma->vm_pgoff = DOOMGPU_FRONT_OFFSET >> PAGE_SHIFT;
	vma->vm_flags |= VM_DONTEXPAND | VM_DONTDUMP;
	return dma_mmap_coherent(d->dev, vma, d->arena_cpu, d->arena_dma,
				 d->arena_bytes);
}

static struct fb_ops doomgpu_fb_ops = {
	.owner = THIS_MODULE,
	.fb_setcolreg = doomgpu_fb_setcolreg,
	.fb_fillrect = sys_fillrect,
	.fb_copyarea = sys_copyarea,
	.fb_imageblit = sys_imageblit,
	.fb_mmap = doomgpu_fb_mmap,
};

static int doomgpu_register_fb(struct doomgpu_device *d)
{
	struct fb_info *info;
	int ret;

	info = framebuffer_alloc(0, d->dev);
	if (!info)
		return -ENOMEM;
	d->fb = info;
	info->par = d;
	strlcpy(info->fix.id, "DoomGPU", sizeof(info->fix.id));
	info->fix.smem_start = d->arena_dma + DOOMGPU_FRONT_OFFSET;
	info->fix.smem_len = DOOMGPU_FRAME_BYTES;
	info->fix.type = FB_TYPE_PACKED_PIXELS;
	info->fix.visual = FB_VISUAL_PSEUDOCOLOR;
	info->fix.line_length = DOOMGPU_FRAME_WIDTH;
	info->fix.accel = FB_ACCEL_NONE;
	info->var.xres = DOOMGPU_FRAME_WIDTH;
	info->var.yres = DOOMGPU_FRAME_HEIGHT;
	info->var.xres_virtual = DOOMGPU_FRAME_WIDTH;
	info->var.yres_virtual = DOOMGPU_FRAME_HEIGHT;
	info->var.bits_per_pixel = 8;
	info->var.activate = FB_ACTIVATE_NOW;
	info->screen_base = (char __iomem *)d->arena_cpu + DOOMGPU_FRONT_OFFSET;
	info->screen_size = DOOMGPU_FRAME_BYTES;
	info->fbops = &doomgpu_fb_ops;
	info->flags = FBINFO_DEFAULT;
	ret = fb_alloc_cmap(&info->cmap, 256, 0);
	if (ret)
		goto err_release;
	ret = register_framebuffer(info);
	if (ret)
		goto err_cmap;
	return 0;

err_cmap:
	fb_dealloc_cmap(&info->cmap);
err_release:
	framebuffer_release(info);
	d->fb = NULL;
	return ret;
}

static void doomgpu_unregister_fb(struct doomgpu_device *d)
{
	if (!d->fb)
		return;
	unregister_framebuffer(d->fb);
	fb_dealloc_cmap(&d->fb->cmap);
	framebuffer_release(d->fb);
	d->fb = NULL;
}

static inline u32 doomgpu_read(struct doomgpu_device *d, u32 offset)
{
	return readl(d->regs + offset);
}

static inline void doomgpu_write(struct doomgpu_device *d, u32 offset,
				 u32 value)
{
	writel(value, d->regs + offset);
}

static int doomgpu_wait_idle(struct doomgpu_device *d)
{
	unsigned long deadline;

	deadline = jiffies + msecs_to_jiffies(DOOMGPU_IDLE_TIMEOUT_MS);
	do {
		if (!(doomgpu_read(d, DOOMGPU_REG_STATUS) & DOOMGPU_STATUS_BUSY))
			return 0;
		udelay(10);
	} while (time_before(jiffies, deadline));

	return -ETIMEDOUT;
}

static void doomgpu_clear_pending_irqs(struct doomgpu_device *d)
{
	unsigned long flags;

	spin_lock_irqsave(&d->irq_lock, flags);
	d->pending_irq = 0;
	spin_unlock_irqrestore(&d->irq_lock, flags);
}

static int doomgpu_stop_locked(struct doomgpu_device *d)
{
	int ret;

	doomgpu_write(d, DOOMGPU_REG_IRQ_ENABLE, 0);
	doomgpu_write(d, DOOMGPU_REG_CONTROL, 0);
	ret = doomgpu_wait_idle(d);
	d->running = false;
	return ret;
}

static int doomgpu_reset_start_locked(struct doomgpu_device *d)
{
	u32 i;
	int ret;

	ret = doomgpu_stop_locked(d);
	if (ret)
		return ret;

	/* SOFT_RESET and RUN must be separate writes by the RTL contract. */
	doomgpu_write(d, DOOMGPU_REG_CONTROL, DOOMGPU_CONTROL_SOFT_RESET);
	doomgpu_write(d, DOOMGPU_REG_ARENA_BASE, lower_32_bits(d->arena_dma));
	doomgpu_write(d, DOOMGPU_REG_ARENA_SIZE, d->arena_bytes);
	doomgpu_write(d, DOOMGPU_REG_FRONT_OFFSET, DOOMGPU_FRONT_OFFSET);
	doomgpu_write(d, DOOMGPU_REG_BACK_OFFSET, DOOMGPU_BACK_OFFSET);
	doomgpu_write(d, DOOMGPU_REG_STRIDE, DOOMGPU_FRAME_WIDTH);
	doomgpu_write(d, DOOMGPU_REG_SCAN_FORMAT,
		      DOOMGPU_SCAN_FORMAT_INDEX8);

	/* Deterministic fallback palette: VGA is visible before Doom uploads one. */
	doomgpu_write(d, DOOMGPU_REG_PALETTE_INDEX, 0);
	for (i = 0; i < 256u; ++i)
		doomgpu_write(d, DOOMGPU_REG_PALETTE_DATA,
			      i | (i << 8) | (i << 16));

	doomgpu_write(d, DOOMGPU_REG_IRQ_STATUS, DOOMGPU_IRQ_ALL);
	doomgpu_clear_pending_irqs(d);
	doomgpu_write(d, DOOMGPU_REG_IRQ_ENABLE,
		      (d->features & DOOMGPU_FEATURE_IRQ) ? DOOMGPU_IRQ_ALL : 0);
	doomgpu_write(d, DOOMGPU_REG_CONTROL, DOOMGPU_CONTROL_RUN);
	d->running = true;
	return 0;
}

static int doomgpu_arena_range(struct doomgpu_device *d, u32 offset,
			       u32 bytes, u32 alignment)
{
	if (!bytes)
		return -EINVAL;
	if (alignment && (offset & (alignment - 1u)))
		return -EINVAL;
	if (offset >= d->arena_bytes || bytes > d->arena_bytes - offset)
		return -ERANGE;
	return 0;
}

static int doomgpu_data_range(struct doomgpu_device *d, u32 offset,
			      u32 bytes, u32 alignment)
{
	if (offset < DOOMGPU_USER_DATA_OFFSET)
		return -ERANGE;
	return doomgpu_arena_range(d, offset, bytes, alignment);
}

static int doomgpu_validate_destination(struct doomgpu_device *d,
					const struct doomgpu_command *cmd,
					u32 width, u32 height)
{
	u32 flags;
	u32 x;
	u32 y;
	u32 x_last;
	u32 y_last;
	u32 base;
	u32 last;

	flags = (cmd->opcode_flags & DOOMGPU_CMD_FLAGS_MASK) >>
		DOOMGPU_CMD_FLAGS_SHIFT;
	x = cmd->xy & 0xffffu;
	y = cmd->xy >> 16;
	if (!width || !height || x >= DOOMGPU_FRAME_WIDTH ||
	    y >= DOOMGPU_FRAME_HEIGHT)
		return -EINVAL;

	x_last = min_t(u32, x + width, DOOMGPU_FRAME_WIDTH) - 1u;
	y_last = min_t(u32, y + height, DOOMGPU_FRAME_HEIGHT) - 1u;
	base = flags & DOOMGPU_CMD_FLAG_DST_BACK_BUFFER ?
		DOOMGPU_BACK_OFFSET : DOOMGPU_FRONT_OFFSET;
	last = base + y_last * DOOMGPU_FRAME_WIDTH + x_last;
	return doomgpu_arena_range(d, last, 1, 1);
}

static int doomgpu_validate_used_words(const struct doomgpu_command *cmd,
				       u16 used_mask)
{
	const u32 *words;
	unsigned int i;

	words = (const u32 *)cmd;
	for (i = 0; i < DOOMGPU_COMMAND_WORDS; ++i) {
		if (!(used_mask & (1u << i)) && words[i])
			return -EINVAL;
	}
	return 0;
}

static int doomgpu_check_flags(const struct doomgpu_command *cmd, u32 allowed)
{
	u32 flags;

	if (cmd->opcode_flags & DOOMGPU_CMD_RESERVED_MASK)
		return -EINVAL;
	flags = (cmd->opcode_flags & DOOMGPU_CMD_FLAGS_MASK) >>
		DOOMGPU_CMD_FLAGS_SHIFT;
	return flags & ~allowed ? -EINVAL : 0;
}

static int doomgpu_validate_copy(struct doomgpu_device *d,
				 const struct doomgpu_command *cmd)
{
	u32 width = cmd->wh & 0xffffu;
	u32 height = cmd->wh >> 16;
	u32 dst_x = cmd->xy & 0xffffu;
	u32 dst_y = cmd->xy >> 16;
	u32 src_x = cmd->src_xy & 0xffffu;
	u32 src_y = cmd->src_xy >> 16;
	u32 clipped_width;
	u32 clipped_height;
	u64 last;
	int ret;

	ret = doomgpu_check_flags(cmd, DOOMGPU_CMD_FLAGS_COPY_RECT);
	if (ret)
		return ret;
	ret = doomgpu_validate_used_words(cmd, DOOMGPU_USED_WORDS_COPY_RECT);
	if (ret)
		return ret;
	ret = doomgpu_validate_destination(d, cmd, width, height);
	if (ret)
		return ret;
	if (!cmd->src_stride)
		return -EINVAL;
	clipped_width = min_t(u32, width, DOOMGPU_FRAME_WIDTH - dst_x);
	clipped_height = min_t(u32, height, DOOMGPU_FRAME_HEIGHT - dst_y);
	if ((u64)src_x + clipped_width > cmd->src_stride)
		return -EINVAL;
	last = (u64)cmd->src_offset +
	       ((u64)src_y + clipped_height - 1u) * cmd->src_stride +
	       src_x + clipped_width - 1u;
	if (cmd->src_offset < DOOMGPU_STAGING_OFFSET || last >= d->arena_bytes)
		return -ERANGE;
	return 0;
}

static int doomgpu_validate_column_nowrap(struct doomgpu_device *d,
					  const struct doomgpu_command *cmd,
					  u32 clipped_height)
{
	u32 phase;
	u32 step;
	u32 i;

	phase = (u32)cmd->v_start;
	step = (u32)cmd->v_step;
	for (i = 0; i < clipped_height; ++i) {
		s32 texel = ((s32)phase) >> 16;
		s64 address = (s64)(u32)cmd->src_offset + (s64)texel;

		if (address < DOOMGPU_USER_DATA_OFFSET ||
		    address >= d->arena_bytes)
			return -ERANGE;
		phase += step;
	}
	return 0;
}

static int doomgpu_validate_column(struct doomgpu_device *d,
				   const struct doomgpu_command *cmd,
				   bool translated)
{
	u32 height;
	u32 y;
	u32 clipped_height;
	u32 texture_height;
	int ret;

	ret = doomgpu_check_flags(cmd, DOOMGPU_CMD_FLAGS_DRAW_COLUMN);
	if (ret)
		return ret;
	ret = doomgpu_validate_used_words(cmd,
		translated ? DOOMGPU_USED_WORDS_DRAW_COLUMN_TRANSLATED :
		DOOMGPU_USED_WORDS_DRAW_COLUMN);
	if (ret)
		return ret;

	height = cmd->wh >> 16;
	if ((cmd->wh & 0xffffu) != 1u || cmd->src_stride != 1u ||
	    (cmd->aux2 & 0xffff0000u))
		return -EINVAL;
	ret = doomgpu_validate_destination(d, cmd, 1, height);
	if (ret)
		return ret;
	ret = doomgpu_data_range(d, cmd->aux0, DOOMGPU_LUT_BYTES,
				 DOOMGPU_LUT_ALIGNMENT);
	if (ret)
		return ret;
	if (translated) {
		ret = doomgpu_data_range(d, cmd->aux1, DOOMGPU_LUT_BYTES,
					 DOOMGPU_LUT_ALIGNMENT);
		if (ret)
			return ret;
	}

	texture_height = cmd->aux2 & 0xffffu;
	if (texture_height)
		return doomgpu_data_range(d, cmd->src_offset,
					  texture_height, 1);

	y = cmd->xy >> 16;
	clipped_height = min_t(u32, height, DOOMGPU_FRAME_HEIGHT - y);
	return doomgpu_validate_column_nowrap(d, cmd, clipped_height);
}

static int doomgpu_validate_fuzz(struct doomgpu_device *d,
				 const struct doomgpu_command *cmd)
{
	u32 height;
	u32 flags;
	int ret;

	ret = doomgpu_check_flags(cmd, DOOMGPU_CMD_FLAGS_DRAW_COLUMN_FUZZ);
	if (ret)
		return ret;
	ret = doomgpu_validate_used_words(cmd,
					DOOMGPU_USED_WORDS_DRAW_COLUMN_FUZZ);
	if (ret)
		return ret;
	flags = (cmd->opcode_flags & DOOMGPU_CMD_FLAGS_MASK) >>
		DOOMGPU_CMD_FLAGS_SHIFT;
	if (flags & DOOMGPU_CMD_FLAG_TRANSPARENT_ZERO)
		return -EINVAL;
	if ((cmd->wh & 0xffffu) != 1u || (cmd->aux0 & ~0x3fu) ||
	    (cmd->aux0 & 0x3fu) >= DOOMGPU_FUZZ_PERIOD)
		return -EINVAL;
	height = cmd->wh >> 16;
	ret = doomgpu_validate_destination(d, cmd, 1, height);
	if (ret)
		return ret;
	return doomgpu_data_range(d, cmd->src_offset, DOOMGPU_LUT_BYTES,
				  DOOMGPU_LUT_ALIGNMENT);
}

static int doomgpu_validate_span(struct doomgpu_device *d,
				 const struct doomgpu_command *cmd)
{
	u32 width;
	int ret;

	ret = doomgpu_check_flags(cmd, DOOMGPU_CMD_FLAGS_DRAW_SPAN);
	if (ret)
		return ret;
	ret = doomgpu_validate_used_words(cmd, DOOMGPU_USED_WORDS_DRAW_SPAN);
	if (ret)
		return ret;
	if ((cmd->wh >> 16) != 1u || cmd->src_stride != 64u ||
	    cmd->aux2 > DOOMGPU_SPAN_MODE_PACKED_6_10)
		return -EINVAL;
	width = cmd->wh & 0xffffu;
	ret = doomgpu_validate_destination(d, cmd, width, 1);
	if (ret)
		return ret;
	ret = doomgpu_data_range(d, cmd->src_offset, DOOMGPU_FLAT_BYTES,
				 DOOMGPU_FLAT_ALIGNMENT);
	if (ret)
		return ret;
	return doomgpu_data_range(d, cmd->aux0, DOOMGPU_LUT_BYTES,
				  DOOMGPU_LUT_ALIGNMENT);
}

static int doomgpu_require_feature(struct doomgpu_device *d, u32 feature)
{
	return d->features & feature ? 0 : -EOPNOTSUPP;
}

static int doomgpu_validate_command(struct doomgpu_device *d,
				    const struct doomgpu_command *cmd)
{
	u32 opcode;
	u32 width;
	u32 height;
	int ret;

	opcode = cmd->opcode_flags & DOOMGPU_CMD_OPCODE_MASK;
	switch (opcode) {
	case DOOMGPU_OP_NOP:
		ret = doomgpu_check_flags(cmd, DOOMGPU_CMD_FLAGS_NOP);
		if (ret)
			return ret;
		return doomgpu_validate_used_words(cmd, 0x0003u);

	case DOOMGPU_OP_CLEAR:
		ret = doomgpu_require_feature(d, DOOMGPU_FEATURE_CLEAR);
		if (ret)
			return ret;
		ret = doomgpu_check_flags(cmd, DOOMGPU_CMD_FLAGS_CLEAR);
		if (ret)
			return ret;
		ret = doomgpu_validate_used_words(cmd, 0x1003u);
		if (ret || (cmd->aux0 & 0xffffff00u))
			return -EINVAL;
		return doomgpu_arena_range(d, DOOMGPU_FRONT_OFFSET,
			DOOMGPU_FRAME_BYTES, 1);

	case DOOMGPU_OP_FILL_RECT:
		ret = doomgpu_require_feature(d, DOOMGPU_FEATURE_FILL_RECT);
		if (ret)
			return ret;
		ret = doomgpu_check_flags(cmd, DOOMGPU_CMD_FLAGS_FILL_RECT);
		if (ret)
			return ret;
		ret = doomgpu_validate_used_words(cmd, 0x1033u);
		if (ret || (cmd->aux0 & 0xffffff00u))
			return -EINVAL;
		width = cmd->wh & 0xffffu;
		height = cmd->wh >> 16;
		return doomgpu_validate_destination(d, cmd, width, height);

	case DOOMGPU_OP_COPY_RECT:
		ret = doomgpu_require_feature(d, DOOMGPU_FEATURE_COPY_RECT);
		return ret ? ret : doomgpu_validate_copy(d, cmd);

	case DOOMGPU_OP_DRAW_COLUMN:
		ret = doomgpu_require_feature(d, DOOMGPU_FEATURE_DRAW_COLUMN);
		return ret ? ret : doomgpu_validate_column(d, cmd, false);

	case DOOMGPU_OP_DRAW_COLUMN_TRANSLATED:
		ret = doomgpu_require_feature(d,
				DOOMGPU_FEATURE_TRANSLATED_COLUMN);
		return ret ? ret : doomgpu_validate_column(d, cmd, true);

	case DOOMGPU_OP_DRAW_COLUMN_FUZZ:
		ret = doomgpu_require_feature(d, DOOMGPU_FEATURE_FUZZ_COLUMN);
		return ret ? ret : doomgpu_validate_fuzz(d, cmd);

	case DOOMGPU_OP_DRAW_SPAN:
		ret = doomgpu_require_feature(d, DOOMGPU_FEATURE_DRAW_SPAN);
		return ret ? ret : doomgpu_validate_span(d, cmd);

	case DOOMGPU_OP_FENCE:
		ret = doomgpu_require_feature(d, DOOMGPU_FEATURE_FENCE);
		if (ret)
			return ret;
		ret = doomgpu_check_flags(cmd, DOOMGPU_CMD_FLAGS_FENCE);
		if (ret)
			return ret;
		return doomgpu_validate_used_words(cmd, 0x0003u);

	/* These opcodes need a frozen word-level contract before exposure. */
	case DOOMGPU_OP_SET_PALETTE:
	case DOOMGPU_OP_END_FRAME:
	default:
		return -EOPNOTSUPP;
	}
}

static irqreturn_t doomgpu_irq(int irq, void *opaque)
{
	struct doomgpu_device *d = opaque;
	unsigned long flags;
	u32 active;

	active = doomgpu_read(d, DOOMGPU_REG_IRQ_STATUS) & DOOMGPU_IRQ_ALL;
	if (!active)
		return IRQ_NONE;

	/* IRQ_STATUS is write-one-to-clear. */
	doomgpu_write(d, DOOMGPU_REG_IRQ_STATUS, active);
	spin_lock_irqsave(&d->irq_lock, flags);
	d->pending_irq |= active;
	spin_unlock_irqrestore(&d->irq_lock, flags);
	wake_up_interruptible(&d->irq_wait);
	return IRQ_HANDLED;
}

static bool doomgpu_has_events(struct doomgpu_device *d, u32 mask)
{
	unsigned long flags;
	bool ready;

	spin_lock_irqsave(&d->irq_lock, flags);
	ready = !!(d->pending_irq & mask);
	spin_unlock_irqrestore(&d->irq_lock, flags);
	return ready;
}

static u32 doomgpu_take_events(struct doomgpu_device *d, u32 mask)
{
	unsigned long flags;
	u32 events;

	spin_lock_irqsave(&d->irq_lock, flags);
	events = d->pending_irq & mask;
	d->pending_irq &= ~events;
	spin_unlock_irqrestore(&d->irq_lock, flags);
	return events;
}

static int doomgpu_open(struct inode *inode, struct file *file)
{
	struct miscdevice *misc = file->private_data;
	struct doomgpu_device *d;

	d = container_of(misc, struct doomgpu_device, miscdev);
	if (atomic_cmpxchg(&d->opened, 0, 1))
		return -EBUSY;
	file->private_data = d;
	return nonseekable_open(inode, file);
}

static int doomgpu_release(struct inode *inode, struct file *file)
{
	struct doomgpu_device *d = file->private_data;

	mutex_lock(&d->lock);
	doomgpu_stop_locked(d);
	mutex_unlock(&d->lock);
	atomic_set(&d->opened, 0);
	return 0;
}

static long doomgpu_get_info(struct doomgpu_device *d, unsigned long arg)
{
	struct doomgpu_uapi_info info;

	memset(&info, 0, sizeof(info));
	info.uapi_version = DOOMGPU_UAPI_VERSION;
	info.device_id = doomgpu_read(d, DOOMGPU_REG_ID);
	info.hw_abi_version = doomgpu_read(d, DOOMGPU_REG_VERSION);
	info.features = d->features;
	info.build_id = doomgpu_read(d, DOOMGPU_REG_BUILD_ID);
	info.arena_bytes = d->arena_bytes;
	info.user_data_offset = DOOMGPU_USER_DATA_OFFSET;
	info.user_data_bytes = d->arena_bytes - DOOMGPU_USER_DATA_OFFSET;
	info.front_offset = DOOMGPU_FRONT_OFFSET;
	info.back_offset = DOOMGPU_BACK_OFFSET;
	info.stride = DOOMGPU_FRAME_WIDTH;
	info.scan_format = DOOMGPU_SCAN_FORMAT_INDEX8;
	info.submit_transport = DOOMGPU_SUBMIT_DIRECT_CSR;
	info.max_submit_commands = DOOMGPU_MAX_SUBMIT_COMMANDS;

	return copy_to_user((void __user *)arg, &info, sizeof(info)) ?
		-EFAULT : 0;
}

static long doomgpu_get_status(struct doomgpu_device *d, unsigned long arg)
{
	struct doomgpu_uapi_status status;

	memset(&status, 0, sizeof(status));
	status.status = doomgpu_read(d, DOOMGPU_REG_STATUS);
	status.error = doomgpu_read(d, DOOMGPU_REG_ERROR);
	status.irq_status = doomgpu_read(d, DOOMGPU_REG_IRQ_STATUS);
	status.completed_fence = doomgpu_read(d,
					      DOOMGPU_REG_COMPLETED_FENCE);
	status.command_count = doomgpu_read(d, DOOMGPU_REG_COMMAND_COUNT);
	status.pixel_count = doomgpu_read(d, DOOMGPU_REG_PIXEL_COUNT);
	status.vblank_count = doomgpu_read(d, DOOMGPU_REG_VBLANK_COUNT);
	status.underflow_count = doomgpu_read(d,
					     DOOMGPU_REG_UNDERFLOW_COUNT);

	return copy_to_user((void __user *)arg, &status, sizeof(status)) ?
		-EFAULT : 0;
}

static long doomgpu_submit(struct doomgpu_device *d, unsigned long arg)
{
	struct doomgpu_uapi_submit submit;
	struct doomgpu_command *commands;
	void __user *user_commands;
	u32 required;
	u32 i;
	u32 word;
	int ret;

	if (copy_from_user(&submit, (void __user *)arg, sizeof(submit)))
		return -EFAULT;
	submit.submitted = 0;
	if (!submit.command_count ||
	    submit.command_count > DOOMGPU_MAX_SUBMIT_COMMANDS)
		return -EINVAL;
	if (submit.commands_ptr > (u64)ULONG_MAX)
		return -EFAULT;
	user_commands = (void __user *)(unsigned long)submit.commands_ptr;
	required = submit.command_count * DOOMGPU_COMMAND_BYTES;
	commands = kcalloc(submit.command_count, sizeof(*commands), GFP_KERNEL);
	if (!commands)
		return -ENOMEM;
	if (copy_from_user(commands, user_commands, required)) {
		ret = -EFAULT;
		goto out_free;
	}

	mutex_lock(&d->lock);
	if (!d->running) {
		ret = -EPIPE;
		goto out_unlock;
	}
	if (doomgpu_read(d, DOOMGPU_REG_STATUS) & DOOMGPU_STATUS_HALTED) {
		ret = -EIO;
		goto out_unlock;
	}
	for (i = 0; i < submit.command_count; ++i) {
		ret = doomgpu_validate_command(d, &commands[i]);
		if (ret)
			goto out_unlock;
	}

	for (i = 0; i < submit.command_count; ++i) {
		const u32 *words = (const u32 *)&commands[i];

		/*
		 * iowrite32 is ordered on the ARM HPS. Avalon waitrequest on the
		 * lightweight bridge stalls each store until DIRECT_CMD accepts it.
		 */
		for (word = 0; word < DOOMGPU_COMMAND_WORDS; ++word)
			iowrite32(words[word],
				  d->regs + DOOMGPU_REG_DIRECT_CMD);
		submit.submitted = i + 1u;
	}
	ret = copy_to_user((void __user *)arg, &submit, sizeof(submit)) ?
		-EFAULT : 0;

out_unlock:
	mutex_unlock(&d->lock);
out_free:
	kfree(commands);
	return ret;
}

static long doomgpu_wait(struct doomgpu_device *d, unsigned long arg)
{
	struct doomgpu_uapi_wait wait;
	long timeout;
	long ret;

	if (copy_from_user(&wait, (void __user *)arg, sizeof(wait)))
		return -EFAULT;
	if (!wait.events || (wait.events & ~DOOMGPU_IRQ_ALL) || wait.reserved ||
	    wait.timeout_ms > DOOMGPU_MAX_WAIT_MS)
		return -EINVAL;
	wait.observed = doomgpu_take_events(d, wait.events);
	if (!wait.observed && wait.timeout_ms) {
		timeout = msecs_to_jiffies(wait.timeout_ms);
		ret = wait_event_interruptible_timeout(d->irq_wait,
			doomgpu_has_events(d, wait.events), timeout);
		if (ret < 0)
			return ret;
		wait.observed = doomgpu_take_events(d, wait.events);
	}
	if (copy_to_user((void __user *)arg, &wait, sizeof(wait)))
		return -EFAULT;
	return wait.observed ? 0 : -ETIMEDOUT;
}

static long doomgpu_set_palette(struct doomgpu_device *d, unsigned long arg)
{
	struct doomgpu_uapi_palette palette;
	void __user *user_colors;
	u32 *colors;
	u32 i;
	long ret;

	if (!(d->features & DOOMGPU_FEATURE_PALETTE))
		return -EOPNOTSUPP;
	if (copy_from_user(&palette, (void __user *)arg, sizeof(palette)))
		return -EFAULT;
	if (!palette.count || palette.count > 256u || palette.first >= 256u ||
	    palette.count > 256u - palette.first ||
	    palette.colors_ptr > (u64)ULONG_MAX)
		return -EINVAL;
	user_colors = (void __user *)(unsigned long)palette.colors_ptr;
	colors = kcalloc(palette.count, sizeof(*colors), GFP_KERNEL);
	if (!colors)
		return -ENOMEM;
	if (copy_from_user(colors, user_colors,
			   palette.count * sizeof(*colors))) {
		ret = -EFAULT;
		goto out_free;
	}
	for (i = 0; i < palette.count; ++i) {
		if (colors[i] & 0xff000000u) {
			ret = -EINVAL;
			goto out_free;
		}
	}

	mutex_lock(&d->lock);
	doomgpu_write(d, DOOMGPU_REG_PALETTE_INDEX, palette.first);
	for (i = 0; i < palette.count; ++i)
		doomgpu_write(d, DOOMGPU_REG_PALETTE_DATA, colors[i]);
	mutex_unlock(&d->lock);
	ret = 0;

out_free:
	kfree(colors);
	return ret;
}

static long doomgpu_ioctl(struct file *file, unsigned int cmd,
			  unsigned long arg)
{
	struct doomgpu_device *d = file->private_data;
	long ret;

	if (_IOC_TYPE(cmd) != DOOMGPU_IOC_MAGIC)
		return -ENOTTY;

	switch (cmd) {
	case DOOMGPU_IOC_GET_INFO:
		return doomgpu_get_info(d, arg);
	case DOOMGPU_IOC_GET_STATUS:
		return doomgpu_get_status(d, arg);
	case DOOMGPU_IOC_RESET_START:
		mutex_lock(&d->lock);
		ret = doomgpu_reset_start_locked(d);
		mutex_unlock(&d->lock);
		return ret;
	case DOOMGPU_IOC_STOP:
		mutex_lock(&d->lock);
		ret = doomgpu_stop_locked(d);
		mutex_unlock(&d->lock);
		return ret;
	case DOOMGPU_IOC_SUBMIT:
		return doomgpu_submit(d, arg);
	case DOOMGPU_IOC_WAIT:
		return doomgpu_wait(d, arg);
	case DOOMGPU_IOC_SET_PALETTE:
		return doomgpu_set_palette(d, arg);
	default:
		return -ENOTTY;
	}
}

static int doomgpu_mmap(struct file *file, struct vm_area_struct *vma)
{
	struct doomgpu_device *d = file->private_data;
	unsigned long bytes;

	bytes = vma->vm_end - vma->vm_start;
	if (vma->vm_pgoff != DOOMGPU_MMAP_OFFSET ||
	    !bytes || bytes > d->arena_bytes - DOOMGPU_USER_DATA_OFFSET)
		return -EINVAL;
	if (!(vma->vm_flags & VM_SHARED))
		return -EINVAL;
	if (d->arena_reserved) {
		unsigned long pfn;

		pfn = ((unsigned long)d->arena_dma + DOOMGPU_USER_DATA_OFFSET) >>
			PAGE_SHIFT;
		vma->vm_flags |= VM_IO | VM_DONTEXPAND | VM_DONTDUMP;
		vma->vm_page_prot = pgprot_noncached(vma->vm_page_prot);
		return remap_pfn_range(vma, vma->vm_start, pfn, bytes,
				       vma->vm_page_prot);
	}

	/*
	 * ARM 3.12 looks up coherent allocations by their exact kernel base,
	 * then applies vm_pgoff. Keep the allocation base and translate the
	 * userspace-visible offset zero past the unmapped guard prefix here.
	 */
	vma->vm_pgoff = DOOMGPU_USER_DATA_OFFSET >> PAGE_SHIFT;
	vma->vm_flags |= VM_DONTEXPAND | VM_DONTDUMP;
	return dma_mmap_coherent(d->dev, vma, d->arena_cpu, d->arena_dma,
				 d->arena_bytes);
}

static void doomgpu_free_arena(struct doomgpu_device *d)
{
	if (d->arena_reserved) {
		if (d->arena_cpu)
			vunmap(d->arena_cpu);
		kfree(d->arena_pages);
		d->arena_pages = NULL;
		d->arena_cpu = NULL;
	} else if (d->arena_cpu) {
		dma_free_coherent(d->dev, d->arena_bytes, d->arena_cpu,
				  d->arena_dma);
		d->arena_cpu = NULL;
	}
}

static unsigned int doomgpu_poll(struct file *file, poll_table *wait)
{
	struct doomgpu_device *d = file->private_data;

	poll_wait(file, &d->irq_wait, wait);
	return doomgpu_has_events(d, DOOMGPU_IRQ_ALL) ?
		POLLIN | POLLRDNORM : 0;
}

static const struct file_operations doomgpu_fops = {
	.owner          = THIS_MODULE,
	.open           = doomgpu_open,
	.release        = doomgpu_release,
	.unlocked_ioctl = doomgpu_ioctl,
#ifdef CONFIG_COMPAT
	.compat_ioctl   = doomgpu_ioctl,
#endif
	.mmap           = doomgpu_mmap,
	.poll           = doomgpu_poll,
	.llseek         = no_llseek,
};

static int doomgpu_probe(struct platform_device *pdev)
{
	struct doomgpu_device *d;
	struct resource *resource;
	u32 id;
	u32 version;
	int ret;

	d = devm_kzalloc(&pdev->dev, sizeof(*d), GFP_KERNEL);
	if (!d)
		return -ENOMEM;
	d->dev = &pdev->dev;
	d->arena_bytes = DOOMGPU_ARENA_BYTES;
	mutex_init(&d->lock);
	atomic_set(&d->opened, 0);
	spin_lock_init(&d->irq_lock);
	init_waitqueue_head(&d->irq_wait);
	INIT_DELAYED_WORK(&d->fb_refresh_work, doomgpu_fb_refresh_work);
	d->fb_fence = 0xfb000000u;

	resource = platform_get_resource(pdev, IORESOURCE_MEM, 0);
	if (!resource || resource_size(resource) != 0x1000u)
		return -EINVAL;
	if (!devm_request_mem_region(&pdev->dev, resource->start,
				     resource_size(resource),
				     dev_name(&pdev->dev)))
		return -EBUSY;
	d->regs = devm_ioremap(&pdev->dev, resource->start,
			       resource_size(resource));
	if (!d->regs)
		return -ENOMEM;

	id = doomgpu_read(d, DOOMGPU_REG_ID);
	version = doomgpu_read(d, DOOMGPU_REG_VERSION);
	if (id != DOOMGPU_DEVICE_ID ||
	    (version >> 16) != (DOOMGPU_ABI_VERSION >> 16)) {
		dev_err(&pdev->dev, "unsupported hardware id=%08x abi=%08x\n",
			id, version);
		return -ENODEV;
	}
	/* The production transport is DIRECT_CMD; never advertise ring fetch. */
	d->features = doomgpu_read(d, DOOMGPU_REG_FEATURES) &
		      ~DOOMGPU_FEATURE_COMMAND_RING;
	if (!(d->features & DOOMGPU_FEATURE_DIRECT_COMMAND) ||
	    !(d->features & DOOMGPU_FEATURE_DDR_DMA)) {
		dev_err(&pdev->dev, "hardware lacks direct-command or DDR DMA feature\n");
		return -ENODEV;
	}

	if (doomgpu_reserved_phys) {
		unsigned long first_pfn;
		unsigned long last_pfn;
		unsigned long pfn;
		unsigned long i;

		if (doomgpu_reserved_phys & (PAGE_SIZE - 1u) ||
		    doomgpu_reserved_phys != DOOMGPU_RESERVED_PHYS ||
		    DOOMGPU_RESERVED_BYTES != 0x04000000u ||
		    d->arena_bytes > DOOMGPU_RESERVED_BYTES ||
		    (u64)doomgpu_reserved_phys + DOOMGPU_RESERVED_BYTES !=
		    0x40000000ULL) {
			dev_err(&pdev->dev,
				"invalid reserved arena phys=%08lx arena=%08x reserve=%08x\n",
				doomgpu_reserved_phys, d->arena_bytes,
				DOOMGPU_RESERVED_BYTES);
			return -EINVAL;
		}
		first_pfn = doomgpu_reserved_phys >> PAGE_SHIFT;
		last_pfn = (doomgpu_reserved_phys + DOOMGPU_RESERVED_BYTES -
			    1u) >> PAGE_SHIFT;
		for (pfn = first_pfn; pfn <= last_pfn; ++pfn) {
			if (!pfn_valid(pfn) || !PageReserved(pfn_to_page(pfn))) {
				dev_err(&pdev->dev,
					"reserved arena page invalid/unreserved pfn=%08lx\n",
					pfn);
				return -EINVAL;
			}
		}
		d->arena_page_count = d->arena_bytes >> PAGE_SHIFT;
		d->arena_pages = kmalloc(d->arena_page_count *
					 sizeof(*d->arena_pages), GFP_KERNEL);
		if (!d->arena_pages)
			return -ENOMEM;
		for (i = 0; i < d->arena_page_count; ++i)
			d->arena_pages[i] = pfn_to_page(first_pfn + i);
		/*
		 * F2SDRAM is not cache coherent with Cortex-A9.  Map the fixed
		 * reserved pages noncached so CPU framebuffer/staging writes are
		 * immediately visible to FPGA DMA, and FPGA writes are immediately
		 * visible to the CPU.  Do not touch the cached lowmem alias.
		 */
		d->arena_cpu = vmap(d->arena_pages, d->arena_page_count, VM_MAP,
				    pgprot_noncached(PAGE_KERNEL));
		if (!d->arena_cpu) {
			kfree(d->arena_pages);
			d->arena_pages = NULL;
			return -ENOMEM;
		}
		d->arena_dma = (dma_addr_t)doomgpu_reserved_phys;
		d->arena_reserved = true;
		memset(d->arena_cpu, 0, d->arena_bytes);
		wmb();
		dev_info(&pdev->dev,
			 "reserved arena mapped phys=%08lx cpu=%p dma=%08x bytes=%08x reserve=%08x\n",
			 doomgpu_reserved_phys, d->arena_cpu,
			 lower_32_bits(d->arena_dma), d->arena_bytes,
			 DOOMGPU_RESERVED_BYTES);
	} else {
		/* Older OF/platform code may leave dma_mask unset. */
		if (!pdev->dev.dma_mask)
			pdev->dev.dma_mask = &pdev->dev.coherent_dma_mask;
		pdev->dev.coherent_dma_mask = DMA_BIT_MASK(32);
		ret = dma_set_mask(&pdev->dev, DMA_BIT_MASK(32));
		if (!ret)
			ret = dma_set_coherent_mask(&pdev->dev, DMA_BIT_MASK(32));
		if (ret) {
			dev_err(&pdev->dev, "32-bit DMA mask is unavailable\n");
			return ret;
		}
		d->arena_cpu = dma_alloc_coherent(&pdev->dev, d->arena_bytes,
						  &d->arena_dma, GFP_KERNEL);
		if (!d->arena_cpu) {
			dev_err(&pdev->dev,
				"cannot allocate 32 MiB coherent arena; use CMA or arena_phys\n");
			return -ENOMEM;
		}
		memset(d->arena_cpu, 0, d->arena_bytes);
	}
	if ((u64)d->arena_dma + d->arena_bytes - 1u > 0xffffffffULL) {
		ret = -ERANGE;
		goto err_free_arena;
	}
	d->irq = platform_get_irq(pdev, 0);
	if (d->irq < 0) {
		ret = d->irq;
		goto err_free_arena;
	}
	ret = devm_request_irq(&pdev->dev, d->irq, doomgpu_irq, 0,
			       dev_name(&pdev->dev), d);
	if (ret)
		goto err_free_arena;
	doomgpu_write(d, DOOMGPU_REG_IRQ_ENABLE, 0);
	doomgpu_write(d, DOOMGPU_REG_CONTROL, DOOMGPU_CONTROL_SOFT_RESET);

	d->miscdev.minor = MISC_DYNAMIC_MINOR;
	d->miscdev.name = "doomgpu";
	d->miscdev.fops = &doomgpu_fops;
	d->miscdev.parent = &pdev->dev;
	d->miscdev.mode = 0600;
	ret = misc_register(&d->miscdev);
	if (ret)
		goto err_free_arena;

	ret = doomgpu_reset_start_locked(d);
	if (ret)
		goto err_misc;
	dev_info(&pdev->dev, "post-clear GPU status=%08x\n",
		 doomgpu_read(d, DOOMGPU_REG_STATUS));
	ret = doomgpu_register_fb(d);
	if (ret)
		goto err_stop;

	platform_set_drvdata(pdev, d);
	schedule_delayed_work(&d->fb_refresh_work, 1);
	dev_info(&pdev->dev,
		 "DoomGPU abi=%08x features=%08x irq=%d arena=%08x fb%d=320x200x8\n",
		 version, d->features, d->irq, lower_32_bits(d->arena_dma),
		 d->fb->node);
	return 0;

err_stop:
	doomgpu_stop_locked(d);
err_misc:
	misc_deregister(&d->miscdev);
err_free_arena:
	doomgpu_free_arena(d);
	return ret;
}

static int doomgpu_remove(struct platform_device *pdev)
{
	struct doomgpu_device *d = platform_get_drvdata(pdev);

	/* Reserve the open state before removing the device node. */
	if (atomic_cmpxchg(&d->opened, 0, -1))
		return -EBUSY;
	cancel_delayed_work_sync(&d->fb_refresh_work);
	doomgpu_unregister_fb(d);
	misc_deregister(&d->miscdev);
	mutex_lock(&d->lock);
	doomgpu_stop_locked(d);
	mutex_unlock(&d->lock);
	doomgpu_free_arena(d);
	return 0;
}

static const struct of_device_id doomgpu_of_match[] = {
	{ .compatible = "codex,de1soc-doomgpu-1.0" },
	{ }
};
MODULE_DEVICE_TABLE(of, doomgpu_of_match);

static struct platform_driver doomgpu_platform_driver = {
	.probe  = doomgpu_probe,
	.remove = doomgpu_remove,
	.driver = {
		.name           = DOOMGPU_DRIVER_NAME,
		.of_match_table = doomgpu_of_match,
	},
};
module_platform_driver(doomgpu_platform_driver);

MODULE_AUTHOR("DE1-SoC DoomGPU project");
MODULE_DESCRIPTION("Validated command/DMA driver for the DE1-SoC DoomGPU");
MODULE_LICENSE("GPL v2");
