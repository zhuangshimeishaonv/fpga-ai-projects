/* SPDX-License-Identifier: GPL-2.0 */
#define _GNU_SOURCE

#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>

#include <linux/doomgpu.h>
#include <doomgpu_abi.h>

#define SMOKE_FENCE_ID 0x534d4f4bu /* "SMOK" */

static int get_status(int fd, struct doomgpu_uapi_status *status)
{
	memset(status, 0, sizeof(*status));
	if (ioctl(fd, DOOMGPU_IOC_GET_STATUS, status) < 0) {
		fprintf(stderr, "GET_STATUS: %s\n", strerror(errno));
		return -1;
	}
	return 0;
}

static void print_status(const char *label,
			 const struct doomgpu_uapi_status *status)
{
	printf("%s: status=%08" PRIx32 " error=%08" PRIx32
	       " irq=%08" PRIx32
	       " fence=%08" PRIx32 " commands=%" PRIu32
	       " pixels=%" PRIu32 " vblank=%" PRIu32
	       " underflow=%" PRIu32 "\n",
	       label, status->status, status->error, status->irq_status,
	       status->completed_fence,
	       status->command_count, status->pixel_count,
	       status->vblank_count, status->underflow_count);
}

static int wait_for_fence(int fd, uint32_t features, uint32_t fence_id)
{
	struct doomgpu_uapi_status status;
	unsigned int attempt;

	if (features & DOOMGPU_FEATURE_IRQ) {
		struct doomgpu_uapi_wait wait;

		memset(&wait, 0, sizeof(wait));
		wait.events = DOOMGPU_IRQ_FENCE | DOOMGPU_IRQ_ERROR;
		wait.timeout_ms = 2000;
		if (ioctl(fd, DOOMGPU_IOC_WAIT, &wait) < 0) {
			fprintf(stderr, "WAIT: %s\n", strerror(errno));
			return -1;
		}
		if (wait.observed & DOOMGPU_IRQ_ERROR) {
			fprintf(stderr, "GPU reported an error IRQ\n");
			return -1;
		}
	}

	for (attempt = 0; attempt < 200; ++attempt) {
		if (get_status(fd, &status))
			return -1;
		if (status.status & DOOMGPU_STATUS_HALTED) {
			print_status("halted", &status);
			return -1;
		}
		if (status.completed_fence == fence_id)
			return 0;
		usleep(10000);
	}
	fprintf(stderr, "fence %08" PRIx32 " timed out\n", fence_id);
	return -1;
}

static int check_info(const struct doomgpu_uapi_info *info)
{
	if (info->uapi_version != DOOMGPU_UAPI_VERSION) {
		fprintf(stderr, "driver UAPI mismatch: got %08" PRIx32 "\n",
			info->uapi_version);
		return -1;
	}
	if (info->device_id != DOOMGPU_DEVICE_ID ||
	    (info->hw_abi_version >> 16) != (DOOMGPU_ABI_VERSION >> 16)) {
		fprintf(stderr,
			"hardware mismatch: id=%08" PRIx32 " abi=%08" PRIx32
			"\n", info->device_id, info->hw_abi_version);
		return -1;
	}
	if (!(info->features & DOOMGPU_FEATURE_DIRECT_COMMAND) ||
	    !(info->features & DOOMGPU_FEATURE_DDR_DMA) ||
	    !(info->features & DOOMGPU_FEATURE_CLEAR) ||
	    !(info->features & DOOMGPU_FEATURE_FENCE)) {
		fprintf(stderr, "required feature is absent: features=%08" PRIx32
			"\n", info->features);
		return -1;
	}
	if (info->arena_bytes != DOOMGPU_ARENA_BYTES ||
	    info->front_offset != DOOMGPU_FRONT_OFFSET ||
	    info->back_offset != DOOMGPU_BACK_OFFSET ||
	    info->stride != DOOMGPU_FRAME_WIDTH ||
	    info->submit_transport != DOOMGPU_SUBMIT_DIRECT_CSR ||
	    info->user_data_offset != DOOMGPU_USER_DATA_OFFSET ||
	    info->user_data_bytes != DOOMGPU_ARENA_BYTES -
		DOOMGPU_USER_DATA_OFFSET) {
		fprintf(stderr, "unexpected arena layout\n");
		return -1;
	}
	return 0;
}

int main(int argc, char **argv)
{
	const char *device = "/dev/doomgpu";
	struct doomgpu_uapi_info info;
	struct doomgpu_uapi_status before;
	struct doomgpu_uapi_status after;
	struct doomgpu_uapi_submit submit;
	struct doomgpu_command commands[3];
	uint8_t *data;
	size_t command_count;
	size_t front_map_offset;
	size_t back_map_offset;
	int fd;
	int result = EXIT_FAILURE;

	if (argc > 2) {
		fprintf(stderr, "usage: %s [/dev/doomgpu]\n", argv[0]);
		return EXIT_FAILURE;
	}
	if (argc == 2)
		device = argv[1];

	fd = open(device, O_RDWR | O_CLOEXEC);
	if (fd < 0) {
		fprintf(stderr, "open %s: %s\n", device, strerror(errno));
		return EXIT_FAILURE;
	}
	memset(&info, 0, sizeof(info));
	if (ioctl(fd, DOOMGPU_IOC_GET_INFO, &info) < 0) {
		fprintf(stderr, "GET_INFO: %s\n", strerror(errno));
		goto out_close;
	}
	printf("DoomGPU id=%08" PRIx32 " hw_abi=%08" PRIx32
	       " uapi=%08" PRIx32 " features=%08" PRIx32
	       " build=%08" PRIx32 "\n",
	       info.device_id, info.hw_abi_version, info.uapi_version,
	       info.features, info.build_id);
	printf("arena=%" PRIu32 " MiB transport=%" PRIu32
	       " front=%08" PRIx32 " back=%08" PRIx32
	       " user-map=[%08" PRIx32 ",+%08" PRIx32 ")\n",
	       info.arena_bytes >> 20, info.submit_transport,
	       info.front_offset, info.back_offset, info.user_data_offset,
	       info.user_data_bytes);
	if (check_info(&info))
		goto out_close;

	data = mmap(NULL, info.user_data_bytes, PROT_READ | PROT_WRITE,
		    MAP_SHARED, fd, DOOMGPU_MMAP_OFFSET);
	if (data == MAP_FAILED) {
		fprintf(stderr, "mmap data arena: %s\n", strerror(errno));
		goto out_close;
	}
	front_map_offset = info.front_offset - info.user_data_offset;
	back_map_offset = info.back_offset - info.user_data_offset;
	memset(data + front_map_offset, 0, DOOMGPU_FRAME_BYTES);
	memset(data + back_map_offset, 0, DOOMGPU_FRAME_BYTES);

	/* RESET_START clears errors and safely programs the kernel-owned arena. */
	if (ioctl(fd, DOOMGPU_IOC_RESET_START) < 0) {
		fprintf(stderr, "RESET_START: %s\n", strerror(errno));
		goto out_unmap;
	}
	if (get_status(fd, &before))
		goto out_stop;
	print_status("before", &before);

	memset(commands, 0, sizeof(commands));
	command_count = 0;
	commands[command_count].opcode_flags =
		doomgpu_pack_opcode_flags(DOOMGPU_OP_CLEAR, 0);
	commands[command_count].fence_id = SMOKE_FENCE_ID - 2u;
	commands[command_count].aux0 = 1u;
	++command_count;

	if (info.features & DOOMGPU_FEATURE_FILL_RECT) {
		commands[command_count].opcode_flags =
			doomgpu_pack_opcode_flags(DOOMGPU_OP_FILL_RECT, 0);
		commands[command_count].fence_id = SMOKE_FENCE_ID - 1u;
		commands[command_count].xy = doomgpu_pack_xy(100, 60);
		commands[command_count].wh = doomgpu_pack_wh(120, 80);
		commands[command_count].aux0 = 2u;
		++command_count;
	}

	commands[command_count].opcode_flags = doomgpu_pack_opcode_flags(
		DOOMGPU_OP_FENCE,
		info.features & DOOMGPU_FEATURE_IRQ ?
		DOOMGPU_CMD_FLAG_IRQ_ON_COMPLETE : 0);
	commands[command_count].fence_id = SMOKE_FENCE_ID;
	++command_count;

	memset(&submit, 0, sizeof(submit));
	submit.commands_ptr = (uint64_t)(uintptr_t)commands;
	submit.command_count = (uint32_t)command_count;
	if (ioctl(fd, DOOMGPU_IOC_SUBMIT, &submit) < 0) {
		fprintf(stderr, "SUBMIT: %s\n", strerror(errno));
		goto out_stop;
	}
	if (submit.submitted != command_count) {
		fprintf(stderr, "short submit: %" PRIu32 "/%lu\n",
			submit.submitted, (unsigned long)command_count);
		goto out_stop;
	}
	if (wait_for_fence(fd, info.features, SMOKE_FENCE_ID))
		goto out_stop;
	if (get_status(fd, &after))
		goto out_stop;
	print_status("after", &after);
	if (after.error != DOOMGPU_ERR_NONE ||
	    after.completed_fence != SMOKE_FENCE_ID ||
	    after.command_count - before.command_count < command_count ||
	    after.pixel_count == before.pixel_count) {
		fprintf(stderr, "counter/fence validation failed\n");
		goto out_stop;
	}

	printf("DOOMGPU_LINUX_SMOKE_PASS fence=%08x submitted=%lu\n",
	       SMOKE_FENCE_ID, (unsigned long)command_count);
	result = EXIT_SUCCESS;

out_stop:
	if (ioctl(fd, DOOMGPU_IOC_STOP) < 0)
		fprintf(stderr, "STOP: %s\n", strerror(errno));
out_unmap:
	munmap(data, info.user_data_bytes);
out_close:
	close(fd);
	return result;
}
