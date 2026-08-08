#include "qwen2g_decode.h"

#include <cstdio>

namespace {

bool run_valid_case(ap_uint<32> eos, unsigned expected_count) {
    ap_uint<32> prompt[3] = {10, 20, 30};
    ap_uint<32> result[4] = {0, 0, 0, 0};
    ap_uint<32> count = 0;
    ap_uint<32> status = 0;
    qwen2g_generate(nullptr, nullptr, nullptr, nullptr,
                    prompt, result, 3, 3, eos, count, status);
    const unsigned expected[3] = {33, 37, 42};
    if ((unsigned)status != 2 || (unsigned)count != expected_count) return false;
    for (unsigned i = 0; i < expected_count; ++i) {
        if ((unsigned)result[i] != expected[i]) return false;
    }
    return true;
}

bool run_invalid_case(unsigned prompt_length, unsigned max_new, unsigned expected_status) {
    ap_uint<32> prompt[1] = {1};
    ap_uint<32> result[1] = {0};
    ap_uint<32> count = 99;
    ap_uint<32> status = 0;
    qwen2g_generate(nullptr, nullptr, nullptr, nullptr,
                    prompt, result, prompt_length, max_new, 151643, count, status);
    return (unsigned)status == expected_status && (unsigned)count == 0;
}

}  // namespace

int main() {
    if (!run_valid_case(151643, 3)) return 1;
    if (!run_valid_case(37, 2)) return 2;
    if (!run_invalid_case(0, 1, 0x80000010U)) return 3;
    if (!run_invalid_case(1, 0, 0x80000011U)) return 4;
    if (!run_invalid_case(4096, 1, 0x80000012U)) return 5;
    std::puts("QWEN2G_PERSISTENT_CONTROLLER_CSIM_PASS");
    return 0;
}
