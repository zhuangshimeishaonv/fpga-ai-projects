#ifndef DE1SOC_VITIS_COMPAT_PLATFORM_H
#define DE1SOC_VITIS_COMPAT_PLATFORM_H

#include <stdint.h>

void init_platform(void);
void cleanup_platform(void);
void Xil_DCacheFlushRange(uint32_t address, uint32_t length);
void Xil_DCacheInvalidateRange(uint32_t address, uint32_t length);

#endif
