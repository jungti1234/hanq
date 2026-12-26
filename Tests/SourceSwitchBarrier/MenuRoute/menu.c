#include <stdint.h>

int32_t TestMenuActivate(uint64_t *started);

int32_t HanQMenuPrepare(void) { return 0; }
int32_t HanQMenuActivate(int32_t pid, int32_t index, uint64_t *started) {
    (void)pid;
    (void)index;
    return TestMenuActivate(started);
}
