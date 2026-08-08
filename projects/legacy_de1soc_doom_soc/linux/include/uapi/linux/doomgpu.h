/* SPDX-License-Identifier: GPL-2.0 WITH Linux-syscall-note */
#ifndef _UAPI_LINUX_DOOMGPU_H
#define _UAPI_LINUX_DOOMGPU_H

#include <linux/ioctl.h>
#include <linux/types.h>

/* Userspace-to-driver ABI. This version is independent of the RTL ABI. */
#define DOOMGPU_UAPI_VERSION          0x00020000u
#define DOOMGPU_IOC_MAGIC             'D'

/* Fixed v1 arena layout. Values remain arena-relative. */
#define DOOMGPU_ARENA_BYTES           0x02000000u
#define DOOMGPU_FRONT_OFFSET          0x00040000u
#define DOOMGPU_BACK_OFFSET           0x00050000u
#define DOOMGPU_STAGING_OFFSET        0x00060000u
#define DOOMGPU_TABLES_OFFSET         0x00070000u
#define DOOMGPU_TEXTURES_OFFSET       0x00080000u
#define DOOMGPU_USER_DATA_OFFSET      DOOMGPU_FRONT_OFFSET

#define DOOMGPU_SUBMIT_DIRECT_CSR     1u

/*
 * mmap(fd, ..., offset=0) exposes only [user_data_offset, arena_bytes). The
 * unused prefix remains an unmapped guard; commands are never stored in the
 * DMA arena. Offsets embedded in commands are still arena-relative, so add
 * user_data_offset to an mmap byte offset when converting it into an address.
 */
#define DOOMGPU_MMAP_OFFSET           0u

struct doomgpu_uapi_info {
	__u32 uapi_version;
	__u32 device_id;
	__u32 hw_abi_version;
	__u32 features;
	__u32 build_id;
	__u32 arena_bytes;
	__u32 user_data_offset;
	__u32 user_data_bytes;
	__u32 front_offset;
	__u32 back_offset;
	__u32 stride;
	__u32 scan_format;
	__u32 submit_transport;
	__u32 max_submit_commands;
	__u32 reserved[2];
};

struct doomgpu_uapi_status {
	__u32 status;
	__u32 error;
	__u32 irq_status;
	__u32 completed_fence;
	__u32 command_count;
	__u32 pixel_count;
	__u32 vblank_count;
	__u32 underflow_count;
	__u32 reserved[4];
};

/* commands_ptr addresses command_count packed 64-byte RTL commands. */
struct doomgpu_uapi_submit {
	__u64 commands_ptr;
	__u32 command_count;
	__u32 submitted;
};

/* events uses the DOOMGPU_IRQ_* bits from doomgpu_abi.h. */
struct doomgpu_uapi_wait {
	__u32 events;
	__u32 timeout_ms;
	__u32 observed;
	__u32 reserved;
};

/* colors_ptr addresses count packed 0x00RRGGBB entries. */
struct doomgpu_uapi_palette {
	__u64 colors_ptr;
	__u32 first;
	__u32 count;
};

#define DOOMGPU_IOC_GET_INFO \
	_IOR(DOOMGPU_IOC_MAGIC, 0x00, struct doomgpu_uapi_info)
#define DOOMGPU_IOC_GET_STATUS \
	_IOR(DOOMGPU_IOC_MAGIC, 0x01, struct doomgpu_uapi_status)
#define DOOMGPU_IOC_RESET_START \
	_IO(DOOMGPU_IOC_MAGIC, 0x02)
#define DOOMGPU_IOC_STOP \
	_IO(DOOMGPU_IOC_MAGIC, 0x03)
#define DOOMGPU_IOC_SUBMIT \
	_IOWR(DOOMGPU_IOC_MAGIC, 0x04, struct doomgpu_uapi_submit)
#define DOOMGPU_IOC_WAIT \
	_IOWR(DOOMGPU_IOC_MAGIC, 0x05, struct doomgpu_uapi_wait)
#define DOOMGPU_IOC_SET_PALETTE \
	_IOW(DOOMGPU_IOC_MAGIC, 0x06, struct doomgpu_uapi_palette)

#endif /* _UAPI_LINUX_DOOMGPU_H */
