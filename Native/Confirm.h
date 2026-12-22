// SPDX-License-Identifier: MPL-2.0
#pragma once
#include <errno.h>
#include <stdint.h>
#include <sys/select.h>
#include <unistd.h>

// The helper gets its own interactive /dev/tty on standard input. Darwin
// poll(2) can immediately return POLLNVAL on this character device.
static inline int PizzaReadConfirmationByte(uint8_t *byte) {
    if (!byte || !isatty(STDIN_FILENO)) return -1;
    fd_set input;
    FD_ZERO(&input);
    FD_SET(STDIN_FILENO, &input);
    struct timeval timeout = { .tv_sec=0, .tv_usec=200000 };
    int ready = select(STDIN_FILENO + 1, &input, NULL, NULL, &timeout);
    if (ready < 0) return errno == EINTR ? 0 : -1;
    if (ready == 0) return 0;
    if (!FD_ISSET(STDIN_FILENO, &input)) return -1;
    ssize_t n = read(STDIN_FILENO, byte, 1);
    if (n < 0 && (errno == EINTR || errno == EAGAIN)) return 0;
    return n == 1 ? 1 : -1;
}
