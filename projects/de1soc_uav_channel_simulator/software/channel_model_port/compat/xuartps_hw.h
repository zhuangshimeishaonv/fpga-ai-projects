#ifndef DE1SOC_VITIS_COMPAT_XUARTPS_HW_H
#define DE1SOC_VITIS_COMPAT_XUARTPS_HW_H

#include <stdint.h>

int XUartPs_IsReceiveData(uint32_t base_address);
uint8_t XUartPs_RecvByte(uint32_t base_address);

#endif
