/* Glue for a1k0n's original donut.c, which is compiled unmodified with
 * `-include donut-pace.h`. The original declares nothing and renders frames
 * as fast as the CPU allows; this supplies the declarations and paces it to
 * ~30fps by sleeping before each printf (one per frame: "\x1b[H"). */
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#define printf(...) (usleep(33000), printf(__VA_ARGS__))
