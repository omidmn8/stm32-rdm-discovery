/* SPDX-License-Identifier: MIT
 * STM32F103C8T6 discovery-only responder, Cortex-M3 Thumb-2.
 * Main flash at 0x08000000. Reset clock: HSI at 8 MHz.
 * PA10 receives RO, PA9 drives DI, PA8 drives DE and active-low /RE.
 */
.syntax unified
.cpu cortex-m3
.thumb
.section .firmware,"ax",%progbits
.balign 4
.equ FLASH, 0x08000000
.equ RCC,   0x40021000
.equ GPIOA, 0x40010800
.equ UART,  0x40013800
.equ USART1, UART
.equ TIM1,  0x40012c00
.equ SYSTICK, 0xe000e010
.equ TICKS, 0xe000e018
.equ FRAME,    0x20000000         /* up to 255 message bytes + 2 checksum bytes */
.equ IDENTITY, 0x20000110         /* six UID bytes, mute byte, final RX tick at +12 */
.equ REPLY,    0x20000120         /* largest reply is the 28-byte unicast ACK */
.equ TX_ONLY,    0x2008
.equ RX_ENABLED, 0x200c
.equ PIN_DIR, 0x100
.equ PIN_TX, 0x200
.equ ST_TXE, 0x80
.equ ST_TC,  0x40
.Limage:
.word 0x20005000
.word FLASH + (.Lreset - .Limage) + 1
.rept 14
.word FLASH + (.Lfault - .Limage) + 1
.endr
.Lfault:
    ldr r0,=GPIOA
    movw r1,#PIN_DIR
    str r1,[r0,#0x14]
1:  b 1b
.Lreset:
    cpsid i
    ldr r0,=RCC
    ldr r1,[r0,#0x18]
    movw r2,#0x4805
    orrs r1,r2
    str r1,[r0,#0x18]
    ldr r1,[r0,#0x18]
    ldr r0,=GPIOA
    movw r1,#0x100
    str r1,[r0,#0x14]              /* PA8 output latch low before enabling driver */
    movw r1,#0x600
    str r1,[r0,#0x10]              /* PA10 pull-up */
    ldr r1,[r0,#4]
    movw r2,#0x0fff               /* only PA8..PA10 */
    bic r1,r1,r2
    movw r2,#0x08a2
    orrs r1,r2
    str r1,[r0,#4]
    /* TIM1_CH3 and USART1_RX share PA10 as an input. Timestamp every
     * falling edge at 1 MHz so ordinary data transitions restart the count. */
    ldr r12,=TIM1
    movs r0,#7
    str r0,[r12,#0x28]             /* PSC: 8 MHz / 8 */
    movs r0,#1
    str r0,[r12,#0x18+4]           /* CCMR2: CC3S=01, direct TI3 */
    str r0,[r12,#0x14]             /* EGR: latch prescaler */
    movw r0,#0x0300
    str r0,[r12,#0x20]             /* CCER: CC3E and CC3P, falling */
    movs r0,#0
    str r0,[r12,#0x10]             /* clear startup flags */
    movs r0,#1
    str r0,[r12]                   /* CR1: enable counter */
    ldr r0,=SYSTICK
    ldr r1,=0x00ffffff
    str r1,[r0,#4]
    movs r1,#0
    str r1,[r0,#8]
    movs r1,#5
    str r1,[r0]
    ldr r5,=IDENTITY
    movs r0,#0
    strb r0,[r5,#6]              /* unmuted at reset */
    /* Experimental manufacturer prefix 7FF0, per-chip FNV-1a suffix. */
    movs r0, #0x7f
    strb r0, [r5]
    movs r0, #0xf0
    strb r0, [r5, #1]
    ldr r0, =0x1ffff7e8
    ldr r1, =0x811c9dc5
    ldr r2, =0x01000193
    movs r3, #12
.Lhash:
    ldrb r4, [r0], #1
    eors r1, r4
    muls r1, r2, r1
    subs r3, #1
    bne .Lhash
    cmn r1, #1                       /* avoid manufacturer broadcast UID */
    bne .Luid_ok
    subs r1, #1
.Luid_ok:
    rev r1, r1
    strb r1, [r5, #2]
    lsrs r1, #8
    strb r1, [r5, #3]
    lsrs r1, #8
    strb r1, [r5, #4]
    lsrs r1, #8
    strb r1, [r5, #5]
    ldr r4,=UART
    movs r0,#32                    /* PCLK2 = 8 MHz; 250000 baud */
    str r0,[r4,#8]
    movw r0,#0x2000                /* 2 stop bits */
    str r0,[r4,#0x10]
    movw r0,#RX_ENABLED            /* TX idles at mark; external driver disabled */
    str r0,[r4,#0x0c]
    ldr r8,=FRAME
    movs r6,#0
.Lfirst_edge:
    ldr r0,[r12,#0x10]
    tst r0,#8                      /* a real falling edge populated CCR3 */
    beq .Lfirst_edge
.Ldiscard:
    movs r6,#0
.Lpoll:
    ldr r2,=GPIOA
    ldr r0,[r2,#8]
    tst r0,#0x400
    bne .Luart
    ldr r1,[r12,#0x3c]             /* CCR3: last falling edge */
    ldr r0,[r12,#0x24]             /* CNT: microseconds modulo 65536 */
    subs r0,r0,r1
    uxth r0,r0
    cmp r0,#88
    blo .Luart
    ldr r3,[r12,#0x3c]             /* ignore an edge racing this sample */
    cmp r1,r3
    bne .Luart
    ldr r3,[r2,#8]
    tst r3,#0x400
    bne .Luart
    /* A qualified low is still present. Restart only the receiver while
     * low; re-enable at mark so a partial break character cannot consume
     * the next start-code slot. Do not touch PA8 or PA9. */
    movw r3,#TX_ONLY
    str r3,[r4,#0x0c]
    ldr r3,[r4]
    ldr r3,[r4,#4]
.Lwait_mark:
    ldr r3,[r2,#8]
    tst r3,#0x400
    beq .Lwait_mark
    movw r3,#RX_ENABLED
    str r3,[r4,#0x0c]
    movs r6,#1                     /* first slot after a timed break and mark */
    b .Lpoll
.Luart:
    ldr r0,[r4]
    tst r0,#0x2f
    beq .Lpoll
    ldr r1,[r4,#4]                 /* read SR, then DR to clear receive flags */
    uxtb r1,r1
    tst r0,#13                     /* ORE, noise, parity: abandon this frame */
    bne .Ldiscard
    tst r0,#0x20
    beq .Ldiscard
    cmp r6,#1
    beq .Lstart
    tst r0,#2                      /* framing errors allowed only on start CC */
    bne .Ldiscard
    cmp r6,#3
    beq .Lrdm
    b .Lpoll
.Lstart:
    cmp r1,#0xcc
    bne .Ldiscard
    strb r1,[r8]
    mov r10,r1
    movs r7,#1
    movs r6,#3
    b .Lpoll
.Lrdm:
    strb r1,[r8,r7]
    cmp r7,#1
    bne .Llength
    cmp r1,#1
    bne .Ldiscard
    b .Lsum
.Llength:
    cmp r7,#2
    bne .Lfield
    cmp r1,#24
    blo .Ldiscard
    mov r9,r1
    b .Lsum
.Lfield:
    cmp r7,#23
    bne .Lchecksum
    adds r2,r1,#24
    cmp r2,r9
    bne .Ldiscard
.Lchecksum:
    cmp r7,r9
    blo .Lsum
    bhi .Lfinish
    mov r11,r1
    adds r7,#1
    b .Lpoll
.Lsum:
    add r10,r10,r1
    adds r7,#1
    b .Lpoll
.Lfinish:
    ldr r2,=TICKS
    ldr r2,[r2]
    ldr r3,=IDENTITY
    str r2,[r3,#12]
    orr r2,r1,r11,lsl #8
    uxth r3,r10
    cmp r2,r3
    bne .Ldiscard
    ldrb r3,[r8,#20]
    cmp r3,#0x10
    bne .Ldiscard
    mov r0,r8
    bl process_rdm
    ldr r12,=TIM1
    b .Ldiscard
.ltorg

/* Lexicographically compare two six-byte wire-order UIDs (r0, r1).
 * Signed result in r0. */
uid_compare:
    movs r2, #6
.Lcompare:
    ldrb r3, [r0], #1
    ldrb r12, [r1], #1
    subs r3, r3, r12
    bne .Lcompared
    subs r2, #1
    bne .Lcompare
.Lcompared:
    mov r0, r3
    bx lr

/* r0 = buffer, r1 = byte count. Returns the low 16 bits of the sum. */
checksum:
    movs r2, #0
.Lreply_sum:
    ldrb r3, [r0], #1
    adds r2, r2, r3
    subs r1, #1
    bne .Lreply_sum
    uxth r0, r2
    bx lr

process_rdm:
    push {r4-r7,lr}
    mov r4,r0                    /* validated incoming discovery request */
    ldr r5,=IDENTITY
    ldr r6,=REPLY
    adds r0, r4, #3
    mov r1, r5
    bl uid_compare
    movs r7, #0                      /* destination class: unicast, all, vendor */
    cmp r0, #0
    beq .Ldestination
    ldr r0, [r4, #5]                 /* unaligned loads supported after chip reset */
    cmn r0, #1
    bne .Ldone
    ldrh r0, [r4, #3]
    movw r1, #0xffff
    cmp r0, r1
    beq .Lall_devices
    ldrh r1, [r5]
    cmp r0, r1
    bne .Ldone
    movs r7, #2
    b .Ldestination
.Lall_devices:
    movs r7, #1
.Ldestination:
    ldrh r1, [r4, #18]
    cmp r1, #0
    bne .Ldone_near
    ldrh r1, [r4, #21]
    rev16 r1, r1
    ldrb r2, [r4, #23]
    cmp r1, #1
    bne .Lmute_request
    cmp r7, #1
    bne .Ldone_near
    cmp r2, #12
    bne .Ldone_near
    ldrb r0, [r5, #6]
    cmp r0, #0
    bne .Ldone_near
    mov r0, r5
    adds r1, r4, #24
    bl uid_compare
    cmp r0, #0
    blt .Ldone_near
    mov r0, r5
    adds r1, r4, #30
    bl uid_compare
    cmp r0, #0
    bgt .Ldone_near
    bl discovery_reply
.Ldone_near:
    b .Ldone
.Lmute_request:
    cmp r2, #0
    bne .Ldone_near
    cmp r1, #2
    beq .Lmute
    cmp r1, #3
    bne .Ldone_near
    movs r0, #0
    b .Lmute_state
.Lmute:
    movs r0, #1
.Lmute_state:
    strb r0, [r5, #6]
    cmp r7, #0
    bne .Ldone_near
    movs r0, #0
    strh r0, [r6, #24]               /* responder control bits = zero */
    movs r2, #2

.Lack:
    movs r0, #0
    strb r0, [r6, #16]
.Lbuild_reply:
    cmp r7, #0
    bne .Ldone                       /* acknowledge only addressed mute / unmute */
    movs r0, #0xcc
    strb r0, [r6]
    movs r0, #1
    strb r0, [r6, #1]
    adds r7, r2, #24
    strb r7, [r6, #2]
    ldr r0, [r4, #9]
    str r0, [r6, #3]
    ldrh r0, [r4, #13]
    strh r0, [r6, #7]
    ldr r0, [r5]
    str r0, [r6, #9]
    ldrh r0, [r5, #4]
    strh r0, [r6, #13]
    ldrb r0, [r4, #15]
    strb r0, [r6, #15]
    movs r0, #0
    strb r0, [r6, #17]
    ldrh r0, [r4, #18]
    strh r0, [r6, #18]
    ldrb r0, [r4, #20]
    adds r0, #1
    strb r0, [r6, #20]
    ldrh r0, [r4, #21]
    strh r0, [r6, #21]
    strb r2, [r6, #23]
    mov r0, r6
    mov r1, r7
    bl checksum
    rev16 r0, r0
    strh r0, [r6, r7]
    adds r1, r7, #2
    mov r0, r6
    movs r2, #0
    bl transmit
.Ldone:
    pop {r4-r7,pc}
.balign 4

discovery_reply:
    push {r4-r7,lr}
    ldr r4, =REPLY
    mov r0, r4
    movs r1, #7
    movs r2, #0xfe
.Lpreamble:
    strb r2, [r0], #1
    subs r1, #1
    bne .Lpreamble
    movs r1, #0xaa
    strb r1, [r0], #1
    ldr r5, =IDENTITY
    movs r6, #6
    movs r7, #0
.Lencode_uid:
    ldrb r1, [r5], #1
    orr r2, r1, #0xaa
    orr r3, r1, #0x55
    strb r2, [r0], #1
    strb r3, [r0], #1
    adds r7, r7, r2
    adds r7, r7, r3
    subs r6, #1
    bne .Lencode_uid
    lsrs r1, r7, #8
    orr r2, r1, #0xaa
    orr r3, r1, #0x55
    strb r2, [r0, #0]
    strb r3, [r0, #1]
    orr r2, r7, #0xaa
    orr r3, r7, #0x55
    strb r2, [r0, #2]
    strb r3, [r0, #3]
    mov r0, r4
    movs r1, #24
    movs r2, #1                      /* discovery has no BREAK */
    bl transmit
    pop {r4-r7,pc}
.ltorg

/* Wait r1 core cycles from SysTick sample r0. Reload is 0xffffff. */
wait_ticks:
    ldr r2, =TICKS
.Lpause:
    ldr r3, [r2]
    subs r3, r0, r3
    ubfx r3, r3, #0, #24
    cmp r3, r1
    blo .Lpause
    bx lr

/* r0 = packet; r1 = length; r2 = 1 for discovery, 0 for standard RDM. */
transmit:
    push {r4-r7,lr}
    mov r4, r0
    mov r5, r1
    mov r6, r2
    ldr r7, =GPIOA
    ldr r0, =IDENTITY
    ldr r0, [r0, #12]
    movw r1, #1920                   /* 240 us from reading the final request byte */
    bl wait_ticks
    cmp r3, #15040                   /* abandon a stale response before 2 ms */
    bhi .Llate
    ldr r0, =USART1
    movw r1, #TX_ONLY
    str r1, [r0, #12]
    movs r1, #PIN_DIR
    str r1, [r7, #0x10]              /* enable driver while TX is marking */
    ldr r0, =TICKS
    ldr r0, [r0]
    movs r1, #32                     /* driver-enable setup, 4 us */
    bl wait_ticks
    cmp r6, #0
    bne .Ltx_bytes
    /* Hold TX as a GPIO for a full RDM break. Restore UART before data. */
    ldr r1, [r7, #4]
    bic r1, r1, #0xf0
    orr r1, r1, #0x20
    str r1, [r7, #4]
    movw r1, #PIN_TX
    str r1, [r7, #0x14]
    ldr r0, =TICKS
    ldr r0, [r0]
    movw r1, #1504                   /* 188 us BREAK */
    bl wait_ticks
    movw r1, #PIN_TX
    str r1, [r7, #0x10]
    ldr r0, =TICKS
    ldr r0, [r0]
    movs r1, #192                    /* 24 us MAB */
    bl wait_ticks
    ldr r1, [r7, #4]
    orr r1, r1, #0x80
    str r1, [r7, #4]
.Ltx_bytes:
    ldr r6, =USART1
.Ltx_next:
    movs r0, #ST_TXE
    bl tx_ready
    cbz r0, .Lrelease
    ldrb r0, [r4], #1
    str r0, [r6, #4]
    subs r5, #1
    bne .Ltx_next
    movs r0, #ST_TC                  /* wait through the last stop bits */
    bl tx_ready
    /* TC was awaited before releasing DE. A timeout also releases the bus. */
.Lrelease:
    movw r0, #PIN_DIR
    str r0, [r7, #0x14]
    ldr r0, [r6]
    ldr r0, [r6, #4]
    movw r0, #RX_ENABLED
    str r0, [r6, #12]
    pop {r4-r7,pc}
.Llate:
    pop {r4-r7,pc}

/* r0 = USART flag. On timeout release the half-duplex bus. */
tx_ready:
    ldr r1, =TICKS
    ldr r2, [r1]
.Ltx_wait:
    ldr r3, [r6]
    tst r3, r0
    bne .Lready
    ldr r3, [r1]
    subs r3, r2, r3
    ubfx r3, r3, #0, #24
    cmp r3, #960                     /* 120 us, greater than two 44 us UART slots */
    blo .Ltx_wait
    movs r0, #0
.Lready:
    bx lr
.ltorg
