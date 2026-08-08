#include <stdint.h>
#include <stdio.h>

#include "doom_exit_policy.h"

#define CHECK(condition, code) do { if (!(condition)) return (code); } while (0)

int main(void)
{
    doom_exit_policy_t policy = { 0, 0 };
    const uint64_t hold = 240000000u;

    CHECK(!doom_exit_policy_update(&policy, 1, 100, hold), 10);
    CHECK(!doom_exit_policy_update(&policy, 1, 100 + hold - 1, hold), 11);
    CHECK(doom_exit_policy_update(&policy, 1, 100 + hold, hold), 12);

    CHECK(!doom_exit_policy_update(&policy, 0, 100 + hold + 1, hold), 20);
    CHECK(!doom_exit_policy_update(&policy, 1, 900000000u, hold), 21);
    CHECK(!doom_exit_policy_update(&policy, 0, 900000001u, hold), 22);
    CHECK(!doom_exit_policy_update(&policy, 1, 1000000000u, hold), 23);
    CHECK(doom_exit_policy_update(&policy, 1, 1000000000u + hold, hold), 24);

    puts("DOOM_EXIT_POLICY_SELFTEST_PASS hold_ticks=240000000");
    return 0;
}
