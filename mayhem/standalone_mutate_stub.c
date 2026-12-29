/* The standalone reproducer has no libFuzzer runtime; fuzz_auth.c's custom mutator references
 * LLVMFuzzerMutate but the run-once driver never calls the mutator. */
#include <stddef.h>
#include <stdint.h>
size_t LLVMFuzzerMutate(uint8_t *data, size_t size, size_t max_size) {
  (void) data;
  (void) max_size;
  return size;
}
