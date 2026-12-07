/* SPDX-License-Identifier: MIT
 * Discovery-only responder for an STM32F103C8T6 running from reset at 8 MHz.
 * This is the C port of rdm.S. All multi-byte RDM fields use wire byte order.
 */
#include <stdint.h>
#include <stdbool.h>

enum {
    UID_SIZE = 6, MAX_FRAME = 257, MAX_REPLY = 28,
    DISCOVERY_COMMAND = 0x10, UNIQUE_BRANCH = 1, MUTE = 2, UN_MUTE = 3
};

static uint8_t uid[UID_SIZE];
static bool muted;

static void init_uid(const volatile uint8_t *chip)
{
    uint32_t hash = 2166136261u;
    for (unsigned i = 0; i < 12; ++i)
        hash = (hash ^ chip[i]) * 16777619u;
    if (hash == UINT32_MAX)
        --hash;
    uid[0] = 0x7f;
    uid[1] = 0xf0;
    for (unsigned i = 0; i < 4; ++i)
        uid[i + 2] = (uint8_t)(hash >> (24 - 8 * i));
    muted = false;
}

static uint16_t get16(const uint8_t *p)
{
    return (uint16_t)((p[0] << 8) | p[1]);
}

static void put16(uint8_t *p, uint16_t n)
{
    p[0] = (uint8_t)(n >> 8);
    p[1] = (uint8_t)n;
}

static uint16_t checksum(const uint8_t *p, unsigned n)
{
    uint16_t sum = 0;
    for (unsigned i = 0; i < n; ++i)
        sum += p[i];
    return sum;
}

static int uid_cmp(const uint8_t *a, const uint8_t *b)
{
    for (unsigned i = 0; i < UID_SIZE; ++i)
        if (a[i] != b[i])
            return (int)a[i] - b[i];
    return 0;
}

static void encode(uint8_t *p, uint8_t v)
{
    p[0] = v | 0xaa;
    p[1] = v | 0x55;
}

static unsigned branch_reply(uint8_t *out)
{
    for (unsigned i = 0; i < 7; ++i)
        out[i] = 0xfe;
    out[7] = 0xaa;
    for (unsigned i = 0; i < UID_SIZE; ++i)
        encode(out + 8 + 2 * i, uid[i]);
    uint16_t sum = checksum(out + 8, 12);
    encode(out + 20, (uint8_t)(sum >> 8));
    encode(out + 22, (uint8_t)sum);
    return 24;
}

/* Called once, immediately after the two checksum bytes have arrived. */
static unsigned process_request(const uint8_t *req, unsigned size, uint8_t *out)
{
    if (size < 26 || req[0] != 0xcc || req[1] != 1 ||
        size != (unsigned)req[2] + 2 || req[2] != 24u + req[23] ||
        req[20] != DISCOVERY_COMMAND || get16(req + 18) != 0 ||
        checksum(req, req[2]) != get16(req + req[2]))
        return 0;

    const uint8_t *dest = req + 3;
    bool direct = uid_cmp(dest, uid) == 0;
    bool all = get16(dest) == 0xffff && get16(dest + 2) == 0xffff &&
               get16(dest + 4) == 0xffff;
    bool group = get16(dest) == get16(uid) && get16(dest + 2) == 0xffff &&
                 get16(dest + 4) == 0xffff;
    uint16_t pid = get16(req + 21);

    if (pid == UNIQUE_BRANCH) {
        if (!all || muted || req[23] != 12 ||
            uid_cmp(uid, req + 24) < 0 || uid_cmp(uid, req + 30) > 0)
            return 0;
        return branch_reply(out);
    }
    if ((!direct && !all && !group) || req[23] != 0 || (pid != MUTE && pid != UN_MUTE))
        return 0;
    muted = pid == MUTE;
    if (!direct)
        return 0;

    out[0] = 0xcc;
    out[1] = 1;
    out[2] = 26;
    for (unsigned i = 0; i < UID_SIZE; ++i) {
        out[3 + i] = req[9 + i];
        out[9 + i] = uid[i];
    }
    out[15] = req[15];
    out[16] = 0;  /* ACK */
    out[17] = 0;  /* message count */
    put16(out + 18, 0);
    out[20] = DISCOVERY_COMMAND + 1;
    put16(out + 21, pid);
    out[23] = 2;
    put16(out + 24, 0);  /* responder control bits */
    put16(out + 26, checksum(out, 26));
    return 28;
}

#define REG(address) (*(volatile uint32_t *)(uintptr_t)(address))
#define RCC_APB2ENR REG(0x40021018u)
#define GPIOA_CRH   REG(0x40010804u)
#define GPIOA_IDR   REG(0x40010808u)
#define GPIOA_SET   REG(0x40010810u)
#define GPIOA_CLR   REG(0x40010814u)
#define TIM1(off)   REG(0x40012c00u + (off))
#define UART(off)   REG(0x40013800u + (off))
#define SYSTICK_CSR REG(0xe000e010u)
#define SYSTICK_RVR REG(0xe000e014u)
#define TICKS       REG(0xe000e018u)

enum { DIR = 1u << 8, TX = 1u << 9, RX = 1u << 10,
       TX_ONLY = 0x2008, RX_ENABLED = 0x200c, TXE = 0x80, TC = 0x40 };

static uint32_t elapsed(uint32_t start)
{
    return (start - TICKS) & 0xffffffu;
}

static void wait_ticks(uint32_t start, unsigned n)
{
    while (elapsed(start) < n) {}
}

static bool tx_ready(unsigned flag)
{
    uint32_t start = TICKS;
    while (!(UART(0) & flag))
        if (elapsed(start) >= 960)
            return false;
    return true;
}

static void transmit(const uint8_t *out, unsigned count, uint32_t request_end)
{
    wait_ticks(request_end, 1920);  /* 240 us */
    if (elapsed(request_end) > 15040)
        return;
    UART(0x0c) = TX_ONLY;
    GPIOA_SET = DIR;
    wait_ticks(TICKS, 32);
    if (out[0] == 0xcc) {          /* standard ACK needs BREAK and MAB */
        GPIOA_CRH = (GPIOA_CRH & ~0xf0u) | 0x20;
        GPIOA_CLR = TX;
        wait_ticks(TICKS, 1504);
        GPIOA_SET = TX;
        wait_ticks(TICKS, 192);
        GPIOA_CRH |= 0x80;
    }
    for (unsigned i = 0; i < count; ++i) {
        if (!tx_ready(TXE))
            goto release;
        UART(4) = out[i];
    }
    (void)tx_ready(TC);
release:
    GPIOA_CLR = DIR;
    (void)UART(0);
    (void)UART(4);
    UART(0x0c) = RX_ENABLED;
}

static void init_bus(void)
{
    RCC_APB2ENR |= 0x4805;         /* AFIO, GPIOA, TIM1, USART1 */
    (void)RCC_APB2ENR;
    GPIOA_CLR = DIR;
    GPIOA_SET = TX | RX;
    GPIOA_CRH = (GPIOA_CRH & ~0xfffu) | 0x8a2;
    TIM1(0x28) = 7;                /* 1 MHz counter */
    TIM1(0x1c) = 1;                /* channel 3 captures TI3 (PA10) */
    TIM1(0x14) = 1;
    TIM1(0x20) = 0x300;            /* capture falling edges */
    TIM1(0x10) = 0;
    TIM1(0) = 1;
    SYSTICK_RVR = 0xffffff;
    TICKS = 0;
    SYSTICK_CSR = 5;
    UART(8) = 32;                  /* 250000 baud at PCLK2 8 MHz */
    UART(0x10) = 0x2000;           /* 8N2 */
    UART(0x0c) = RX_ENABLED;
}

static bool accept_break(void)
{
    if (GPIOA_IDR & RX)
        return false;
    uint16_t edge = (uint16_t)TIM1(0x3c);
    if ((uint16_t)(TIM1(0x24) - edge) < 88 ||
        (uint16_t)TIM1(0x3c) != edge || (GPIOA_IDR & RX))
        return false;
    UART(0x0c) = TX_ONLY;
    (void)UART(0);
    (void)UART(4);
    while (!(GPIOA_IDR & RX)) {}
    UART(0x0c) = RX_ENABLED;
    return true;
}

void reset_handler(void)
{
    uint8_t frame[MAX_FRAME], reply[MAX_REPLY];
    unsigned n = 0;
    bool armed = false;
    __asm__ volatile ("cpsid i" ::: "memory");
    init_uid((const volatile uint8_t *)0x1ffff7e8u);
    init_bus();
    while (!(TIM1(0x10) & 8)) {}
    for (;;) {
        if (accept_break()) {
            armed = true;
            n = 0;
            continue;
        }
        unsigned sr = UART(0);
        if (!(sr & 0x2f))
            continue;
        uint8_t b = (uint8_t)UART(4);
        if (!armed)
            continue;
        /* Only the first CC following a measured break may carry FE. */
        if (!(sr & 0x20) || (sr & 13) || ((sr & 2) && n != 0) ||
            (n == 0 && b != 0xcc) || (n == 1 && b != 1) ||
            (n == 2 && b < 24) || (n == 23 && 24u + b != frame[2])) {
            armed = false;
            continue;
        }
        frame[n++] = b;
        if (n >= 3 && n == (unsigned)frame[2] + 2) {
            uint32_t end = TICKS;
            armed = false;
            unsigned count = process_request(frame, n, reply);
            if (count)
                transmit(reply, count, end);
        }
    }
}

static void fault_handler(void)
{
    GPIOA_CLR = DIR;
    for (;;) {}
}

/* Only the core vectors are needed. External interrupts stay masked. */
#define FAULT ((uintptr_t)fault_handler)
__attribute__((section(".vectors"), used))
const uintptr_t vectors[16] = {
    0x20005000u, (uintptr_t)reset_handler, FAULT, FAULT,
    FAULT, FAULT, FAULT, FAULT, FAULT, FAULT, FAULT, FAULT,
    FAULT, FAULT, FAULT, FAULT
};
