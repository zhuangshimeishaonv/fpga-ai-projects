#ifndef DOOM_EXIT_POLICY_H
#define DOOM_EXIT_POLICY_H

#include <stdint.h>

typedef struct
{
    uint64_t started_at;
    uint8_t active;
} doom_exit_policy_t;

/*
 * Return one only after a continuous hold.  Releasing any exit gesture
 * resets the timer, so an ordinary short Escape press remains available to
 * Doom's own menu.
 */
static inline int doom_exit_policy_update(doom_exit_policy_t *policy,
                                          int gesture_active,
                                          uint64_t now,
                                          uint64_t hold_ticks)
{
    if (!gesture_active)
    {
        policy->active = 0;
        policy->started_at = 0;
        return 0;
    }

    if (!policy->active)
    {
        policy->active = 1;
        policy->started_at = now;
        return hold_ticks == 0;
    }

    return now - policy->started_at >= hold_ticks;
}

#endif
