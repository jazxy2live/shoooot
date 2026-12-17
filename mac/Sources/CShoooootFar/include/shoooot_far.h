#include <stdbool.h>
#include <stdint.h>

/// Answers calls from paired phones on other networks, and passes them to `port` on this computer.
/// `secret` and `pass` are 32 bytes each. Returns NULL if it couldn't start.
void *_Nullable shoooot_far_start(const uint8_t *_Nonnull secret, const uint8_t *_Nonnull pass, uint16_t port);
/// Waits up to `milliseconds` for it to be on the internet.
bool shoooot_far_is_reachable(const void *_Nonnull far, uint32_t milliseconds);
void shoooot_far_stop(void *_Nonnull far);
