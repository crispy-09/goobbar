// goobshm.h: the one C call the host needs that Swift can't make (shm_open is variadic).
#include <stddef.h>
/// A POSIX shared memory object of `bytes`, already unlinked (only descriptors reach it), sized once. On macOS a
/// shared memory object's size can be set only once, so whoever is given the descriptor can't shrink it later.
/// Returns the descriptor, or -1 (errno set).
int goob_shm_create(size_t bytes);
