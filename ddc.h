#include <stdint.h>
#include <stdbool.h>
// All calls block (70 ms to about 2 s) and must be made from one thread at a time.
bool dock_present(void);
bool dock_get(uint8_t vcp, int *cur, int *max);
bool dock_send(uint8_t vcp, int value); // one message, unverified: for intermediate steps
bool dock_set(uint8_t vcp, int value);  // sends, reads back, retries
