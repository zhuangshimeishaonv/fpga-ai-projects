#ifndef DE1SOC_VITIS_COMPAT_SLEEP_H
#define DE1SOC_VITIS_COMPAT_SLEEP_H

#include <stdint.h>

int usleep(uint32_t microseconds);
unsigned int sleep(unsigned int seconds);

#endif
