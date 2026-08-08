#ifndef DE1SOC_VITIS_COMPAT_XAXIDMA_H
#define DE1SOC_VITIS_COMPAT_XAXIDMA_H

#include <stdint.h>

typedef uintptr_t UINTPTR;

#define XST_SUCCESS 0
#define XST_FAILURE 1

#define XAXIDMA_DMA_TO_DEVICE 0
#define XAXIDMA_DEVICE_TO_DMA 1

typedef struct {
    uint16_t DeviceId;
    uint32_t BaseAddress;
} XAxiDma_Config;

typedef struct {
    uint16_t device_id;
    uint8_t initialized;
} XAxiDma;

XAxiDma_Config *XAxiDma_LookupConfig(uint16_t device_id);
int XAxiDma_CfgInitialize(XAxiDma *instance, XAxiDma_Config *config);
void XAxiDma_Reset(XAxiDma *instance);
int XAxiDma_ResetIsDone(XAxiDma *instance);
int XAxiDma_Busy(XAxiDma *instance, int direction);
int XAxiDma_SimpleTransfer(XAxiDma *instance,
                           uintptr_t buffer_address,
                           uint32_t length,
                           int direction);

#endif
