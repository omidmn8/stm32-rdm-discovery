# STM32 RDM discovery

A discovery-only firmware for the STM32F103C8T6 Blue Pill. An RDM controller on the RS-485 bus can discover, mute and unmute the board by its six-byte UID. The device sends no names and drives no lighting outputs. It ignores ordinary DMX, GET and SET. Controllers that require DEVICE_INFO or other management responses to populate a fixture view may show only a discovery result or omit it from that view.

## Files

| File | Use |
| --- | --- |
| rdm.S | Cortex-M3 Thumb-2 assembly used to build the supplied images |
| rdm.c | Standalone C implementation for the same device and discovery behavior |
| rdm.bin | Raw flash image, 1,152 bytes, starting at 0x08000000 |
| rdm.hex | Intel HEX with flash addresses, ready for STM32CubeProgrammer |
| rdm.bits.txt | The same image written as zeros and ones, eight bits per byte, most significant bit first |
| flash.ld | Linker script for the C implementation |

## Connect and discover

Connect an RDM-capable USB interface between the computer and the RS-485 bus. Connect its data pair to the board's half-duplex transceiver according to the transceiver's data polarity. Use a transceiver with 3.3 V-compatible logic. The Blue Pill USB socket does not implement a USB RDM endpoint in this firmware.

| STM32 pin | Transceiver pin |
| --- | --- |
| PA10 | RO |
| PA9 | DI |
| PA8 | DE and active-low /RE joined together |
| GND | Logic GND |

Use ST-LINK on SWD to program and verify rdm.hex, then reset into main flash. If using rdm.bin, enter address 0x08000000. In the controller, run a fresh full discovery. The same board should show the same UID as the original v4 responder. A controller may supply its own manufacturer description or retain a label from an earlier scan.

## Identity and protocol

The UID is 7FF0:xxxxxxxx. The final eight hexadecimal digits come from 32-bit FNV-1a over the twelve factory UID bytes in ascending address order from 0x1FFFF7E8. The all-ones suffix is remapped to FFFFFFFE to avoid the manufacturer broadcast address. The hash is deterministic and collisions are possible. 7FF0 is an experimental prefix. Production devices need an assigned manufacturer ID and unique device IDs. See the [ESTA manufacturer registry](https://tsp.esta.org/tsp/working_groups/CP/mfctrIDs.php).

| Command | PID | Behavior |
| --- | --- | --- |
| DISC_UNIQUE_BRANCH | 0x0001 | If unmuted and within both inclusive bounds, send seven FE bytes, AA, the masked UID and masked checksum. |
| DISC_MUTE | 0x0002 | Mute discovery and acknowledge a directly addressed request. |
| DISC_UN_MUTE | 0x0003 | Unmute discovery and acknowledge a directly addressed request. |

Global and matching manufacturer broadcast mute/unmute update state silently. An ACK carries a BREAK and mark after break. The special branch response starts with its preamble. The v4 peripheral setup is retained, including 8 MHz HSI, USART1 at 250 kbaud 8N2, a TIM1-qualified receive break and the narrow first-CC framing-error workaround.

## Build

Use the GNU Arm Embedded toolchain from this directory. For the assembly implementation:

```sh
arm-none-eabi-as -mcpu=cortex-m3 -mthumb rdm.S -o rdm.o
arm-none-eabi-objcopy -O binary -j .firmware rdm.o rdm.bin
arm-none-eabi-objcopy -I binary -O ihex --change-addresses=0x08000000 rdm.bin rdm.hex
```

For the C implementation:

```sh
arm-none-eabi-gcc -std=c11 -mcpu=cortex-m3 -mthumb -Os -ffreestanding -fno-builtin -nostdlib -T flash.ld rdm.c -o rdm-c.elf
arm-none-eabi-objcopy -O ihex rdm-c.elf rdm-c.hex
arm-none-eabi-objcopy -O binary rdm-c.elf rdm-c.bin
```

The packaged images were assembled from rdm.S with LLVM 19. The SHA-256 digest of rdm.bin is `d9273d5bdb4af3eaaedda8cec487143db46b9e3eb4b6670ea16283eb7eea7d5c`.

The parent v4 discovery firmware was bench-tested. This stripped image was tested in an instruction/peripheral model with the captured branch request, two chip IDs, inclusive bounds, mute and unmute, malformed frames, transmit timeouts and bus release. The portable C protocol code was compiled on the host and its replies compared with the assembled firmware. The full C source was syntax-checked for Cortex-M3. The packaged images still need confirmation on physical hardware.

## License

MIT. See LICENSE.
