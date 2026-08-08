#include "random_streams_generated.h"

/*
 * The authoritative Vitis randn_gen.c/rand_gen.c files contain initialized
 * float arrays.  They live in .data and must not be regenerated or cleared
 * between jobs; only the model's BSS counters are reset by the runtime.
 */
void channel_random_streams_init(void)
{
}
