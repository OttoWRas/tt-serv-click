// CPU self-test. Every stage folds its results into a checksum and shows part
// of it on the output pins. Compiled for the host as well, where the same
// source gives the expected values.
#include <stdint.h>
#ifdef HOST
#include <stdio.h>
static void out(uint8_t v) { printf("%02x\n", v); }
static uint8_t in(void) { return 0x5a; }
static uint32_t timer(void) { static uint32_t t; return t++; }
static uint32_t rams[2][64];
#define RAM(i) ((volatile uint32_t *)rams[i])
#else
#define GPIO (*(volatile uint32_t *)0x02000000)
static void out(uint8_t v) { GPIO = v; }
static uint8_t in(void) { return GPIO; }
static uint32_t timer(void) { return (&GPIO)[1]; }   // 24 bits
#define RAM(i) ((volatile uint32_t *)(0x01008000 + ((i) << 23)))
#endif

static uint32_t h = 0x811c9dc5;
static uint32_t state;

static __attribute__((noinline)) void mix(uint32_t v) {
  state ^= v + (state << 6) + (state >> 2) + 0x9e3779b9;
}
static __attribute__((noinline)) void show(int stage) {
  uint32_t x = state;
  out(0x80 | stage);                    // marker, then checksum bytes
  for (int i = 0; i < 4; i++) { out(x & 0x7f); out(0x80 | 0x40 | i); x >>= 8; }
}

// Loads from flash, between fetches from flash
static const volatile uint32_t rom[3] = {0xcafe1234, 0x80017fff, 0x00ff55aa};

volatile uint8_t b[16];
volatile uint16_t hw[8];
volatile uint32_t w[8];

int main(void) {
  volatile uint32_t va = 0xdeadbeef, vb = 0x12345678;
  volatile int32_t sa = -1234567, sb = 89;
  state = h & 0;                        // .bss is not cleared
  uint32_t a = va, c = vb;

  mix(a + c); mix(a - c); mix(a ^ c); mix(a | c); mix(a & c);
  mix(a < c); mix(c < a); mix(sa < sb); mix(sb < sa); mix(sa < -5); mix(a < 77u);
  mix(rom[0]); mix(rom[1]); mix(((const volatile uint8_t *)rom)[9]);
  mix((uint32_t)(int32_t)((const volatile int16_t *)rom)[3]);
  show(1);

  for (int i = 0; i < 32; i += 5) { mix(a << i); mix(a >> i); mix((uint32_t)(sa >> i)); }
  mix(a << 31); mix(a >> 31); mix((uint32_t)(sa >> 31));
  mix(a << 7); mix(c >> 13); mix((uint32_t)(sa >> 4));
  show(2);

  for (int i = 0; i < 16; i++) b[i] = (uint8_t)(i * 5 + 0x70);
  for (int i = 0; i < 8; i++) hw[i] = (uint16_t)(0x7ffc + i);
  for (int i = 0; i < 8; i++) w[i] = a + (uint32_t)i;
  for (int i = 0; i < 16; i++) { mix(b[i]); mix((uint32_t)(int32_t)(int8_t)b[i]); }
  for (int i = 0; i < 8; i++) { mix(hw[i]); mix((uint32_t)(int32_t)(int16_t)hw[i]); mix(w[i]); }
  show(3);

  w[1] = 0; ((volatile uint8_t *)w)[6] = 0xa5; ((volatile uint16_t *)w)[2] = 0x1234;
  mix(w[1]);
  if (sa < 0) mix(1); if (sa >= 0) mix(2); if (a > c) mix(3); if (a <= c) mix(4);
  if (sa == sb) mix(5); if (sa != sb) mix(6);
  mix(in());
  show(4);

  // Both RAMs, at the same places: they must not see each other's writes
  for (int i = 0; i < 4; i++) { RAM(0)[i] = a + (uint32_t)i; RAM(1)[i] = c - (uint32_t)i; }
  ((volatile uint8_t *)RAM(1))[5] = 0x77;
  ((volatile uint16_t *)RAM(0))[5] = 0x8899;
  for (int i = 0; i < 4; i++) { mix(RAM(0)[i]); mix(RAM(1)[i]); }
  // The timer counts up, and a write to it changes neither it nor the pins
  uint32_t t0 = timer(), d = 0;
#ifndef HOST
  (&GPIO)[1] = 0;
#endif
  for (int i = 0; i < 100 && d < 3; i++) d = (timer() - t0) & 0xffffff;
  mix(d < 1000);
  show(5);
  out(0xe0 | (d >= 3));                 // e0: it stands still, there is no clock
  return 0;
}
