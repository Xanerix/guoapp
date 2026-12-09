#include <stdlib.h>

#ifdef _WIN32
__declspec(dllexport)
#else
__attribute__((visibility("default")))
#endif
void DuanjuFree(char* value) {
    free(value);
}
