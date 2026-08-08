#define _CRT_SECURE_NO_WARNINGS
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0600
#endif

#include <windows.h>
#include <setupapi.h>
#include <initguid.h>
#include <inttypes.h>
#include <malloc.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

#include "xdma_public.h"

#ifdef _MSC_VER
#pragma comment(lib, "setupapi.lib")
#endif

#define PATH_CAPACITY 4096U
#define TRANSFER_CHUNK (8U * 1024U * 1024U)
#define DDR_C0_LIMIT UINT64_C(0x80000000)
#define METADATA_ADDRESS UINT64_C(0x00000000)
#define METADATA_BYTES UINT64_C(16777216)
#define MODEL_ADDRESS UINT64_C(0x01000000)
#define MODEL_BYTES UINT64_C(1547047424)
#define PROMPT_ADDRESS UINT64_C(0x79000000)
#define RESULT_ADDRESS UINT64_C(0x79010000)
#define CONTROL_BASE UINT64_C(0x100200000)
#define MIG_STATUS_BASE UINT64_C(0x100300000)
#define CONTEXT_TOKENS UINT32_C(4096)

#define REG_AP_CTRL 0x00U
#define REG_WEIGHTS 0x10U
#define REG_SCALES 0x1cU
#define REG_PARAMS 0x28U
#define REG_KV_CACHE 0x34U
#define REG_PROMPT_TOKENS 0x40U
#define REG_RESULT_TOKENS 0x4cU
#define REG_PROMPT_LENGTH 0x58U
#define REG_MAX_NEW_TOKENS 0x60U
#define REG_EOS_TOKEN_ID 0x68U
#define REG_GENERATED_COUNT 0x70U
#define REG_STATUS 0x80U

struct channels {
    HANDLE h2c;
    HANDLE c2h;
};

static void close_channels(struct channels *channels);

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

static int parse_u32(const char *text, uint32_t *value) {
    char *end = NULL;
    unsigned long long parsed = strtoull(text, &end, 0);
    if (text == end || *end != '\0' || parsed > UINT32_MAX) return 0;
    *value = (uint32_t)parsed;
    return 1;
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
    int length = snprintf(path, sizeof(path), "%s\\%s", base, node);
    if (length < 0 || (size_t)length >= sizeof(path)) {
        fprintf(stderr, "XDMA device path is too long.\n");
        return INVALID_HANDLE_VALUE;
    }
    handle = CreateFileA(path, access, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL,
                         OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    if (handle == INVALID_HANDLE_VALUE) print_error(path);
    return handle;
}

static int open_channels(struct channels *channels, char *base) {
    channels->h2c = INVALID_HANDLE_VALUE;
    channels->c2h = INVALID_HANDLE_VALUE;
    if (!find_device(base, PATH_CAPACITY)) {
        fprintf(stderr, "No XDMA device found.\n");
        return 0;
    }
    channels->h2c = open_channel(base, "h2c_0", GENERIC_WRITE);
    channels->c2h = open_channel(base, "c2h_0", GENERIC_READ);
    if (channels->h2c == INVALID_HANDLE_VALUE ||
        channels->c2h == INVALID_HANDLE_VALUE) {
        close_channels(channels);
        channels->h2c = INVALID_HANDLE_VALUE;
        channels->c2h = INVALID_HANDLE_VALUE;
        return 0;
    }
    return 1;
}

static void close_channels(struct channels *channels) {
    if (channels->h2c != INVALID_HANDLE_VALUE) CloseHandle(channels->h2c);
    if (channels->c2h != INVALID_HANDLE_VALUE) CloseHandle(channels->c2h);
}

static int transfer(HANDLE handle, uint64_t address, void *buffer,
                    DWORD length, int write) {
    LARGE_INTEGER offset;
    DWORD transferred = 0;
    BOOL ok;
    offset.QuadPart = (LONGLONG)address;
    if (!SetFilePointerEx(handle, offset, NULL, FILE_BEGIN)) {
        print_error("SetFilePointerEx");
        return 0;
    }
    ok = write ? WriteFile(handle, buffer, length, &transferred, NULL)
               : ReadFile(handle, buffer, length, &transferred, NULL);
    if (!ok) {
        print_error(write ? "H2C WriteFile" : "C2H ReadFile");
        fprintf(stderr, "address=0x%" PRIx64 " requested=%lu transferred=%lu\n",
                address, (unsigned long)length, (unsigned long)transferred);
        return 0;
    }
    if (transferred != length) {
        fprintf(stderr, "%s short transfer.\n",
                write ? "H2C WriteFile" : "C2H ReadFile");
        fprintf(stderr, "address=0x%" PRIx64 " requested=%lu transferred=%lu\n",
                address, (unsigned long)length, (unsigned long)transferred);
        return 0;
    }
    return 1;
}

static int write_u32(HANDLE h2c, uint32_t offset, uint32_t value) {
    return transfer(h2c, CONTROL_BASE + offset, &value,
                    (DWORD)sizeof(value), 1);
}

static int write_u64(HANDLE h2c, uint32_t offset, uint64_t value) {
    return write_u32(h2c, offset, (uint32_t)value) &&
           write_u32(h2c, offset + 4U, (uint32_t)(value >> 32));
}

static int read_u32_at(HANDLE c2h, uint64_t address, uint32_t *value) {
    return transfer(c2h, address, value, (DWORD)sizeof(*value), 0);
}

static int read_control_u32(HANDLE c2h, uint32_t offset, uint32_t *value) {
    return read_u32_at(c2h, CONTROL_BASE + offset, value);
}

static int file_size(const char *path, uint64_t *size) {
    struct _stati64 status;
    if (_stati64(path, &status) != 0 || status.st_size < 0) return 0;
    *size = (uint64_t)status.st_size;
    return 1;
}

static int range_in_c0(uint64_t address, uint64_t length) {
    return length != 0 && address < DDR_C0_LIMIT &&
           length <= DDR_C0_LIMIT - address;
}

static int write_file_to_ddr(HANDLE h2c, const char *path,
                             uint64_t address, uint64_t expected_size) {
    FILE *file = NULL;
    unsigned char *buffer = NULL;
    uint64_t size = 0;
    uint64_t offset = 0;
    int result = 0;

    if (!file_size(path, &size)) {
        fprintf(stderr, "Cannot stat input file: %s\n", path);
        return 0;
    }
    if (size != expected_size || !range_in_c0(address, size)) {
        fprintf(stderr, "Unexpected file size or C0 range: %s size=%" PRIu64 "\n",
                path, size);
        return 0;
    }
    file = fopen(path, "rb");
    buffer = (unsigned char *)_aligned_malloc(TRANSFER_CHUNK, 4096);
    if (!file || !buffer) goto cleanup;

    while (offset < size) {
        uint64_t remaining = size - offset;
        DWORD chunk = remaining > TRANSFER_CHUNK
            ? TRANSFER_CHUNK : (DWORD)remaining;
        if (fread(buffer, 1, (size_t)chunk, file) != (size_t)chunk ||
            !transfer(h2c, address + offset, buffer, chunk, 1)) goto cleanup;
        offset += chunk;
        if ((offset & UINT64_C(0x0fffffff)) == 0 || offset == size) {
            printf("LOAD_PROGRESS file=%s bytes=%" PRIu64 "/%" PRIu64 "\n",
                   path, offset, size);
            fflush(stdout);
        }
    }
    result = 1;
cleanup:
    if (file) fclose(file);
    if (buffer) _aligned_free(buffer);
    return result;
}

static int read_file_exact(const char *path, void *buffer, size_t size) {
    FILE *file = fopen(path, "rb");
    int result;
    if (!file) return 0;
    result = fread(buffer, 1, size, file) == size && fgetc(file) == EOF;
    fclose(file);
    return result;
}

static int command_info(void) {
    struct channels channels;
    char base[PATH_CAPACITY];
    uint32_t mig_status = 0;
    uint32_t ap_ctrl = 0;
    uint32_t qwen_status = 0;
    uint32_t generated_count = 0;
    int result = 0;
    if (!open_channels(&channels, base)) return 0;
    if (!read_u32_at(channels.c2h, MIG_STATUS_BASE, &mig_status) ||
        !read_control_u32(channels.c2h, REG_AP_CTRL, &ap_ctrl) ||
        !read_control_u32(channels.c2h, REG_STATUS, &qwen_status) ||
        !read_control_u32(channels.c2h, REG_GENERATED_COUNT,
                          &generated_count)) goto cleanup;
    printf("XDMA_DEVICE=%s\n", base);
    printf("MIG_STATUS=0x%08" PRIx32
           " c0_calib=%u c1_calib=%u c0_mmcm=%u c1_mmcm=%u"
           " c0_ui_rst=%u c1_ui_rst=%u c0_aresetn=%u c1_aresetn=%u\n",
           mig_status,
           (mig_status >> 0) & 1U, (mig_status >> 1) & 1U,
           (mig_status >> 2) & 1U, (mig_status >> 3) & 1U,
           (mig_status >> 4) & 1U, (mig_status >> 5) & 1U,
           (mig_status >> 6) & 1U, (mig_status >> 7) & 1U);
    printf("QWEN_CONTROL ap_ctrl=0x%08" PRIx32
           " status=0x%08" PRIx32 " generated_count=%" PRIu32 "\n",
           ap_ctrl, qwen_status, generated_count);
    result = 1;
cleanup:
    close_channels(&channels);
    return result;
}

static int command_load(const char *metadata_path, const char *model_path) {
    struct channels channels;
    char base[PATH_CAPACITY];
    int result = 0;
    if (!open_channels(&channels, base)) return 0;
    if (!write_file_to_ddr(channels.h2c, metadata_path,
                            METADATA_ADDRESS, METADATA_BYTES) ||
        !write_file_to_ddr(channels.h2c, model_path,
                            MODEL_ADDRESS, MODEL_BYTES)) goto cleanup;
    printf("QWEN_MODEL_LOAD_PASS metadata=0x%08" PRIx64
           " model=0x%08" PRIx64 " model_end=0x%08" PRIx64 "\n",
           METADATA_ADDRESS, MODEL_ADDRESS, MODEL_ADDRESS + MODEL_BYTES);
    result = 1;
cleanup:
    close_channels(&channels);
    return result;
}

static int command_run(const char *prompt_path, const char *output_path,
                       uint32_t max_new_tokens, uint32_t eos_token_id,
                       uint32_t timeout_ms) {
    struct channels channels;
    char base[PATH_CAPACITY];
    uint64_t prompt_bytes64 = 0;
    uint32_t prompt_bytes;
    uint32_t prompt_length;
    uint32_t *prompt = NULL;
    uint32_t *result_tokens = NULL;
    uint32_t ap_ctrl = 0;
    uint32_t status = 0;
    uint32_t generated_count = 0;
    uint32_t progress_count = 0;
    ULONGLONG start_tick;
    ULONGLONG last_progress_tick;
    FILE *output = NULL;
    int result = 0;

    if (!file_size(prompt_path, &prompt_bytes64) || prompt_bytes64 == 0 ||
        prompt_bytes64 > CONTEXT_TOKENS * sizeof(uint32_t) ||
        (prompt_bytes64 & 3U) != 0) {
        fprintf(stderr, "Invalid prompt token file: %s\n", prompt_path);
        return 0;
    }
    prompt_bytes = (uint32_t)prompt_bytes64;
    prompt_length = prompt_bytes / (uint32_t)sizeof(uint32_t);
    if (max_new_tokens == 0 || max_new_tokens > CONTEXT_TOKENS ||
        prompt_length + max_new_tokens > CONTEXT_TOKENS) {
        fprintf(stderr, "Prompt plus generation exceeds context.\n");
        return 0;
    }
    prompt = (uint32_t *)malloc(prompt_bytes);
    result_tokens = (uint32_t *)malloc((size_t)max_new_tokens * sizeof(uint32_t));
    if (!prompt || !result_tokens ||
        !read_file_exact(prompt_path, prompt, prompt_bytes)) goto cleanup_memory;
    if (!open_channels(&channels, base)) goto cleanup_memory;

    if (!transfer(channels.h2c, PROMPT_ADDRESS, prompt, prompt_bytes, 1) ||
        !read_control_u32(channels.c2h, REG_AP_CTRL, &ap_ctrl) ||
        !write_u64(channels.h2c, REG_WEIGHTS, 0) ||
        !write_u64(channels.h2c, REG_SCALES, 0) ||
        !write_u64(channels.h2c, REG_PARAMS, 0) ||
        !write_u64(channels.h2c, REG_KV_CACHE, 0) ||
        !write_u64(channels.h2c, REG_PROMPT_TOKENS, PROMPT_ADDRESS) ||
        !write_u64(channels.h2c, REG_RESULT_TOKENS, RESULT_ADDRESS) ||
        !write_u32(channels.h2c, REG_PROMPT_LENGTH, prompt_length) ||
        !write_u32(channels.h2c, REG_MAX_NEW_TOKENS, max_new_tokens) ||
        !write_u32(channels.h2c, REG_EOS_TOKEN_ID, eos_token_id) ||
        !write_u32(channels.h2c, REG_AP_CTRL, 1U)) goto cleanup_channels;

    start_tick = GetTickCount64();
    last_progress_tick = start_tick;
    for (;;) {
        ULONGLONG now;
        if (!read_control_u32(channels.c2h, REG_AP_CTRL, &ap_ctrl)) {
            goto cleanup_channels;
        }
        if ((ap_ctrl & 0x2U) != 0) break;
        now = GetTickCount64();
        if (now - last_progress_tick >= 1000U) {
            if (!read_control_u32(channels.c2h, REG_GENERATED_COUNT,
                                  &progress_count)) {
                goto cleanup_channels;
            }
            printf("QWEN_PROGRESS phase=%s generated=%" PRIu32
                   " elapsed_ms=%" PRIu64 "\n",
                   progress_count == 0 ? "prefill" : "generate",
                   progress_count, (uint64_t)(now - start_tick));
            fflush(stdout);
            last_progress_tick = now;
        }
        if (now - start_tick >= timeout_ms) {
            fprintf(stderr, "Qwen timeout: AP_CTRL=0x%08" PRIx32 "\n", ap_ctrl);
            goto cleanup_channels;
        }
        Sleep(10);
    }
    if (!read_control_u32(channels.c2h, REG_STATUS, &status) ||
        !read_control_u32(channels.c2h, REG_GENERATED_COUNT, &generated_count)) {
        goto cleanup_channels;
    }
    if (status != 2 || generated_count == 0 || generated_count > max_new_tokens) {
        fprintf(stderr, "Qwen failed: status=0x%08" PRIx32
                        " generated=%" PRIu32 "\n", status, generated_count);
        goto cleanup_channels;
    }
    if (!transfer(channels.c2h, RESULT_ADDRESS, result_tokens,
                  generated_count * (uint32_t)sizeof(uint32_t), 0)) {
        goto cleanup_channels;
    }
    output = fopen(output_path, "wb");
    if (!output || fwrite(result_tokens, sizeof(uint32_t), generated_count, output)
                   != generated_count) goto cleanup_channels;
    fclose(output);
    output = NULL;
    printf("QWEN_RUN_PASS prompt_tokens=%" PRIu32 " generated_tokens=%" PRIu32
           " status=0x%08" PRIx32 " elapsed_ms=%" PRIu64 "\n",
           prompt_length, generated_count, status,
           (uint64_t)(GetTickCount64() - start_tick));
    result = 1;

cleanup_channels:
    if (output) fclose(output);
    close_channels(&channels);
cleanup_memory:
    free(prompt);
    free(result_tokens);
    return result;
}

static void usage(const char *program) {
    fprintf(stderr,
        "Usage:\n"
        "  %s info\n"
        "  %s load --metadata <metadata.bin> --model <model.bin>\n"
        "  %s run --prompt <tokens.bin> --output <tokens.bin>"
        " --max-new <n> --eos <id> [--timeout-ms <n>]\n",
        program, program, program);
}

int main(int argc, char **argv) {
    if (argc == 2 && strcmp(argv[1], "info") == 0) {
        return command_info() ? 0 : 2;
    }
    if (argc == 6 && strcmp(argv[1], "load") == 0) {
        const char *metadata = NULL;
        const char *model = NULL;
        int index;
        for (index = 2; index < argc; index += 2) {
            if (strcmp(argv[index], "--metadata") == 0) metadata = argv[index + 1];
            else if (strcmp(argv[index], "--model") == 0) model = argv[index + 1];
            else { usage(argv[0]); return 1; }
        }
        if (!metadata || !model) { usage(argv[0]); return 1; }
        return command_load(metadata, model) ? 0 : 3;
    }
    if (argc >= 10 && strcmp(argv[1], "run") == 0) {
        const char *prompt = NULL;
        const char *output = NULL;
        uint32_t max_new = 0;
        uint32_t eos = 0;
        uint32_t timeout_ms = UINT32_C(1800000);
        int index;
        for (index = 2; index + 1 < argc; index += 2) {
            if (strcmp(argv[index], "--prompt") == 0) prompt = argv[index + 1];
            else if (strcmp(argv[index], "--output") == 0) output = argv[index + 1];
            else if (strcmp(argv[index], "--max-new") == 0) {
                if (!parse_u32(argv[index + 1], &max_new)) return 1;
            } else if (strcmp(argv[index], "--eos") == 0) {
                if (!parse_u32(argv[index + 1], &eos)) return 1;
            } else if (strcmp(argv[index], "--timeout-ms") == 0) {
                if (!parse_u32(argv[index + 1], &timeout_ms)) return 1;
            } else { usage(argv[0]); return 1; }
        }
        if (!prompt || !output || !max_new || index != argc) {
            usage(argv[0]);
            return 1;
        }
        return command_run(prompt, output, max_new, eos, timeout_ms) ? 0 : 4;
    }
    usage(argv[0]);
    return 1;
}
