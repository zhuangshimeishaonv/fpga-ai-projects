#ifndef DE1SOC_VITIS_COMPAT_XIL_PRINTF_H
#define DE1SOC_VITIS_COMPAT_XIL_PRINTF_H

#include <stdarg.h>
#include <stdio.h>

int de1soc_model_printf(const char *format, ...);
int de1soc_model_fflush(void *stream);

#define printf de1soc_model_printf
#define xil_printf de1soc_model_printf
#define fflush de1soc_model_fflush

#endif
