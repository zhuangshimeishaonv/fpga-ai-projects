#define _CRT_SECURE_NO_WARNINGS

#include <windows.h>
#include <setupapi.h>
#include <initguid.h>
#include <inttypes.h>
#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "xdma_public.h"

#pragma comment(lib, "setupapi.lib")

#define PATH_CAPACITY 4096U
#define CONTROL_BASE UINT64_C(0x100200000)
#define CONTROL_LIMIT (CONTROL_BASE + UINT64_C(0x10000))
#define DDR_LIMIT UINT64_C(0x100000000)
#define GEMV_LANES UINT64_C(16)
#define GEMV_MAX_COLS UINT32_C(512)

#define REG_AP_CTRL 0x00U
#define REG_WEIGHTS 0x10U
#define REG_INPUT 0x1cU
#define REG_OUTPUT 0x28U
#define REG_ROWS 0x34U
#define REG_COLS 0x3cU

struct options {
    uint64_t weights;
    uint64_t input;
    uint64_t output;
    uint32_t rows;
    uint32_t cols;
    uint32_t timeout_ms;
    const char *output_file;
    const char *expected_file;
};

static void print_error(const char *operation) {
    DWORD code = GetLastError();
    char *message = NULL;
    FormatMessageA(FORMAT_MESSAGE_ALLOCATE_BUFFER | FORMAT_MESSAGE_FROM_SYSTEM |
                       FORMAT_MESSAGE_IGNORE_INSERTS,
                   NULL, code, 0, (char *)&message, 0, NULL);
    fprintf(stderr, "%s failed (Win32 error %lu)%s%s\n", operation,
            (unsigned long)code, message ? ": " : "", message ? message : "");
    if (message) LocalFree(message);
}

static int parse_u64(const char *text, uint64_t *value) {
    char *end = NULL;
    unsigned long long parsed = strtoull(text, &end, 0);
    if (text == end || *end != '\0') return 0;
    *value = (uint64_t)parsed;
    return 1;
}

static int parse_options(int argc, char **argv, struct options *options) {
    int index;
    memset(options, 0, sizeof(*options));
    options->timeout_ms = 5000;
    if (argc < 2 || strcmp(argv[1], "run") != 0) return 0;
    for (index = 2; index < argc; ++index) {
        const char *value;
        uint64_t parsed;
        if (index + 1 >= argc) return 0;
        value = argv[++index];
        if (strcmp(argv[index - 1], "--weights") == 0) {
            if (!parse_u64(value, &options->weights)) return 0;
        } else if (strcmp(argv[index - 1], "--input") == 0) {
            if (!parse_u64(value, &options->input)) return 0;
        } else if (strcmp(argv[index - 1], "--output") == 0) {
            if (!parse_u64(value, &options->output)) return 0;
        } else if (strcmp(argv[index - 1], "--rows") == 0) {
            if (!parse_u64(value, &parsed) || parsed > UINT32_MAX) return 0;
            options->rows = (uint32_t)parsed;
        } else if (strcmp(argv[index - 1], "--cols") == 0) {
            if (!parse_u64(value, &parsed) || parsed > UINT32_MAX) return 0;
            options->cols = (uint32_t)parsed;
        } else if (strcmp(argv[index - 1], "--timeout-ms") == 0) {
            if (!parse_u64(value, &parsed) || parsed > UINT32_MAX) return 0;
            options->timeout_ms = (uint32_t)parsed;
        } else if (strcmp(argv[index - 1], "--output-file") == 0) {
            options->output_file = value;
        } else if (strcmp(argv[index - 1], "--expected") == 0) {
            options->expected_file = value;
        } else {
            return 0;
        }
    }
    return options->rows != 0 && options->cols != 0 &&
           options->output_file != NULL;
}

static int find_device(char *base_path, size_t capacity) {
    HDEVINFO info;
    SP_DEVICE_INTERFACE_DATA interface_data;
    DWORD required = 0;
    PSP_DEVICE_INTERFACE_DETAIL_DATA_A detail = NULL;
    int result = 0;

    info = SetupDiGetClassDevsA(&GUID_DEVINTERFACE_XDMA, NULL, NULL,
                                DIGCF_PRESENT | DIGCF_DEVICEINTERFACE);
    if (info == INVALID_HANDLE_VALUE) return 0;
    memset(&interface_data, 0, sizeof(interface_data));
    interface_data.cbSize = sizeof(interface_data);
    if (!SetupDiEnumDeviceInterfaces(info, NULL, &GUID_DEVINTERFACE_XDMA, 0,
                                     &interface_data)) goto cleanup;
    SetupDiGetDeviceInterfaceDetailA(info, &interface_data, NULL, 0, &required, NULL);
    detail = (PSP_DEVICE_INTERFACE_DETAIL_DATA_A)malloc(required);
    if (!detail) goto cleanup;
    memset(detail, 0, required);
    detail->cbSize = sizeof(*detail);
    if (!SetupDiGetDeviceInterfaceDetailA(info, &interface_data, detail, required,
                                          NULL, NULL)) goto cleanup;
    if (strlen(detail->DevicePath) + 1 > capacity) goto cleanup;
    strcpy(base_path, detail->DevicePath);
    result = 1;
cleanup:
    free(detail);
    SetupDiDestroyDeviceInfoList(info);
    return result;
}

static HANDLE open_channel(const char *base, const char *node, DWORD access) {
    char path[PATH_CAPACITY];
    HANDLE handle;
    if (snprintf(path, sizeof(path), "%s\\%s", base, node) < 0) {
        return INVALID_HANDLE_VALUE;
    }
    handle = CreateFileA(path, access, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL,
                         OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    if (handle == INVALID_HANDLE_VALUE) print_error(path);
    return handle;
}

static int transfer(HANDLE handle, uint64_t address, void *buffer,
                    DWORD length, int write) {
    LARGE_INTEGER offset;
    DWORD transferred = 0;
    BOOL ok;
    offset.QuadPart = (LONGLONG)address;
    if (!SetFilePointerEx(handle, offset, NULL, FILE_BEGIN)) return 0;
    ok = write ? WriteFile(handle, buffer, length, &transferred, NULL)
               : ReadFile(handle, buffer, length, &transferred, NULL);
    if (!ok || transferred != length) {
        print_error(write ? "H2C WriteFile" : "C2H ReadFile");
        return 0;
    }
    return 1;
}

static int write_u32(HANDLE h2c, uint32_t offset, uint32_t value) {
    return transfer(h2c, CONTROL_BASE + offset, &value, sizeof(value), 1);
}

static int write_u64(HANDLE h2c, uint32_t offset, uint64_t value) {
    return write_u32(h2c, offset, (uint32_t)value) &&
           write_u32(h2c, offset + 4U, (uint32_t)(value >> 32));
}

static int read_u32(HANDLE c2h, uint32_t offset, uint32_t *value) {
    return transfer(c2h, CONTROL_BASE + offset, value, sizeof(*value), 0);
}

static int read_file_exact(const char *path, void *buffer, size_t size) {
    FILE *file = fopen(path, "rb");
    int ok;
    if (!file) return 0;
    ok = fread(buffer, 1, size, file) == size && fgetc(file) == EOF;
    fclose(file);
    return ok;
}

static int range_in_ddr(uint64_t address, uint64_t length) {
    return address < DDR_LIMIT && length != 0 && length <= DDR_LIMIT - address;
}

static int run(const char *base, const struct options *options) {
    HANDLE h2c = INVALID_HANDLE_VALUE, c2h = INVALID_HANDLE_VALUE;
    uint32_t *actual = NULL, *expected = NULL;
    uint64_t row_stride =
        ((uint64_t)options->cols + GEMV_LANES - 1U) / GEMV_LANES * GEMV_LANES;
    uint64_t weight_bytes = (uint64_t)options->rows * row_stride;
    uint64_t input_bytes = row_stride;
    uint64_t output_bytes = (uint64_t)options->rows * sizeof(uint32_t);
    DWORD start_tick;
    FILE *output_file = NULL;
    uint32_t control = 0;
    int result = 0;
    uint32_t index;

    if (options->cols > GEMV_MAX_COLS || output_bytes > MAXDWORD ||
        (options->weights & 0xFU) != 0 || (options->input & 0xFU) != 0 ||
        (options->output & 0x3U) != 0 ||
        !range_in_ddr(options->weights, weight_bytes) ||
        !range_in_ddr(options->input, input_bytes) ||
        !range_in_ddr(options->output, output_bytes)) {
        fprintf(stderr, "Invalid GEMV address or shape.\n");
        return 0;
    }
    h2c = open_channel(base, "h2c_0", GENERIC_WRITE);
    c2h = open_channel(base, "c2h_0", GENERIC_READ);
    if (h2c == INVALID_HANDLE_VALUE || c2h == INVALID_HANDLE_VALUE) goto cleanup;

    if (!write_u64(h2c, REG_WEIGHTS, options->weights) ||
        !write_u64(h2c, REG_INPUT, options->input) ||
        !write_u64(h2c, REG_OUTPUT, options->output) ||
        !write_u32(h2c, REG_ROWS, options->rows) ||
        !write_u32(h2c, REG_COLS, options->cols) ||
        !write_u32(h2c, REG_AP_CTRL, 1U)) goto cleanup;

    start_tick = GetTickCount();
    for (;;) {
        if (!read_u32(c2h, REG_AP_CTRL, &control)) goto cleanup;
        if ((control & 0x2U) != 0) break;
        if (GetTickCount() - start_tick >= options->timeout_ms) {
            fprintf(stderr, "GEMV timeout: AP_CTRL=0x%08" PRIx32 "\n", control);
            goto cleanup;
        }
        Sleep(1);
    }

    actual = (uint32_t *)malloc((size_t)output_bytes);
    if (!actual || !transfer(c2h, options->output, actual, (DWORD)output_bytes, 0)) {
        goto cleanup;
    }
    output_file = fopen(options->output_file, "wb");
    if (!output_file || fwrite(actual, 1, (size_t)output_bytes, output_file) != output_bytes) {
        goto cleanup;
    }
    fclose(output_file);
    output_file = NULL;

    if (options->expected_file) {
        expected = (uint32_t *)malloc((size_t)output_bytes);
        if (!expected || !read_file_exact(options->expected_file, expected,
                                          (size_t)output_bytes)) goto cleanup;
        for (index = 0; index < options->rows; ++index) {
            if (actual[index] != expected[index]) {
                fprintf(stderr, "Mismatch row %u: expected=%" PRId32
                                " actual=%" PRId32 "\n",
                        index, (int32_t)expected[index], (int32_t)actual[index]);
                goto cleanup;
            }
        }
    }

    printf("GEMV PASSED: rows=%" PRIu32 " cols=%" PRIu32
           " weights=0x%" PRIx64 " input=0x%" PRIx64
           " output=0x%" PRIx64 " AP_CTRL=0x%08" PRIx32 "\n",
           options->rows, options->cols, options->weights, options->input,
           options->output, control);
    result = 1;
cleanup:
    if (output_file) fclose(output_file);
    free(actual);
    free(expected);
    if (h2c != INVALID_HANDLE_VALUE) CloseHandle(h2c);
    if (c2h != INVALID_HANDLE_VALUE) CloseHandle(c2h);
    return result;
}

int main(int argc, char **argv) {
    struct options options;
    char base[PATH_CAPACITY];
    if (!parse_options(argc, argv, &options)) {
        fprintf(stderr,
                "Usage: %s run --weights <addr> --input <addr> --output <addr> "
                "--rows <n> --cols <n> --output-file <file> "
                "[--expected <file>] [--timeout-ms <n>]\n", argv[0]);
        return 1;
    }
    if (!find_device(base, sizeof(base))) {
        fprintf(stderr, "No XDMA device found.\n");
        return 2;
    }
    return run(base, &options) ? 0 : 3;
}
