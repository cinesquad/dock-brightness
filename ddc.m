// DDC/CI through a Synaptics MST hub (Dell WD19TB): the DDC packet is wrapped in a
// DisplayPort sideband REMOTE_I2C_READ addressed to the hub's downstream port.
// On this dock REMOTE_I2C_WRITE is acknowledged but has no effect, so sets also use
// a READ message, whose write phase carries the command.
#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import "ddc.h"
typedef CFTypeRef DP;
extern DP IODPDeviceCreateWithService(CFAllocatorRef, io_service_t) CF_RETURNS_RETAINED __attribute__((weak_import));
extern IOReturn IODPDeviceReadDPCD(DP, uint32_t, void *, uint32_t) __attribute__((weak_import));
extern IOReturn IODPDeviceWriteDPCD(DP, uint32_t, void *, uint32_t) __attribute__((weak_import));
static int gPort = -1;

static uint8_t crc(const uint8_t *d, int bits, int width, int poly) {
    int r = 0;
    for (int i = 0; i < bits + width; i++) {
        r = (r << 1) | (i < bits ? (d[i / 8] >> (7 - i % 8)) & 1 : 0);
        if (r & (1 << width)) r ^= poly;
    }
    return (uint8_t)r;
}

// The device is looked up every time, so replugging and sleep need no special handling.
static DP openHub(void) CF_RETURNS_RETAINED;
static DP openHub(void) {
    if (!IODPDeviceCreateWithService || !IODPDeviceReadDPCD || !IODPDeviceWriteDPCD) return NULL;
    io_iterator_t it;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPDPDeviceProxy"), &it)) return NULL;
    DP found = NULL; io_service_t s;
    while ((s = IOIteratorNext(it))) {
        CFTypeRef loc = IORegistryEntryCreateCFProperty(s, CFSTR("Location"), NULL, 0);
        if (!found && loc && CFEqual(loc, CFSTR("External"))) {
            DP d = IODPDeviceCreateWithService(NULL, s);
            uint8_t down = 0, oui[3] = {0};
            if (d && !IODPDeviceReadDPCD(d, 0x005, &down, 1) && (down & 1) &&
                !IODPDeviceReadDPCD(d, 0x500, oui, 3) && oui[0] == 0x90 && oui[1] == 0xcc && oui[2] == 0x24) found = d;
            else if (d) CFRelease(d);
        }
        if (loc) CFRelease(loc);
        IOObjectRelease(s);
    }
    IOObjectRelease(it);
    return found;
}

static bool replyReady(DP d) {
    uint8_t a = 0, b = 0;
    IODPDeviceReadDPCD(d, 0x201, &a, 1); IODPDeviceReadDPCD(d, 0x2003, &b, 1);
    return (a | b) & 0x10;
}
// The hub interrupts macOS about every 3 ms until its reply is taken, which stalls this
// link for seconds. Measured on a WD19TB: reading the whole reply and then acknowledging
// once at 0x201 gives 3-5 interrupts; acknowledging without reading gave up to 1000, and
// acknowledging at 0x2003 about 100. Keep this order.
static bool takeReply(DP d, uint8_t r[48]) {
    bool ok = true;
    for (int o = 0; o < 48; o += 16) ok &= !IODPDeviceReadDPCD(d, 0x1400 + o, r + o, 16);
    uint8_t a = 0x10;
    IODPDeviceWriteDPCD(d, 0x201, &a, 1);
    return ok;
}

// Writes `n` bytes to I2C 0x37 behind `port`, waits 60 ms, reads `want` bytes back.
static bool transact(DP d, int port, const uint8_t *w, int n, uint8_t *out, int want) {
    uint8_t m[48] = {0x10, 0, 0xC0}; int k = 3;
    m[k++] = 0x22; m[k++] = (uint8_t)(port << 4 | 1); m[k++] = 0x37; m[k++] = (uint8_t)n;
    memcpy(m + k, w, n); k += n;
    m[k++] = 0x06; m[k++] = 0x37; m[k++] = (uint8_t)want;
    m[k] = crc(m + 3, (k - 3) * 8, 8, 0x1d5); k++;
    m[1] = (uint8_t)(k - 3);
    m[2] |= crc(m, 20, 4, 0x13);
    uint8_t r[48] = {0};
    if (replyReady(d)) { takeReply(d, r); usleep(20000); }
    for (int o = 0; o < k; o += 16)
        if (IODPDeviceWriteDPCD(d, 0x1000 + o, m + o, k - o > 16 ? 16 : k - o)) return false;
    usleep(75000); // the reply takes about 68 ms
    for (int t = 0; t < 6; t++, usleep(40000)) {
        if (!replyReady(d)) continue;
        if (!takeReply(d, r) || r[3] != 0x22 || (r[4] & 0x0f) != port || r[5] != want) return false;
        memcpy(out, r + 6, want);
        return true;
    }
    return false;
}

static bool getOn(DP d, int port, uint8_t vcp, int *cur, int *max) {
    uint8_t q[5] = {0x51, 0x82, 0x01, vcp, (uint8_t)(0x6e ^ 0x51 ^ 0x82 ^ 0x01 ^ vcp)}, r[12];
    if (!transact(d, port, q, 5, r, 12)) return false;
    uint8_t x = 0x50; for (int i = 0; i < 10; i++) x ^= r[i];
    // The VCP check rejects stale replies to an earlier question.
    if (x != r[10] || r[1] != 0x88 || r[2] != 0x02 || r[3] != 0 || r[4] != vcp) return false;
    *max = r[6] << 8 | r[7]; *cur = r[8] << 8 | r[9];
    return true;
}

static bool getRetry(DP d, uint8_t vcp, int *cur, int *max) {
    if (gPort >= 0) for (int i = 0; i < 3; i++) { if (getOn(d, gPort, vcp, cur, max)) return true; usleep(60000); }
    static const int order[8] = {2, 1, 3, 0, 4, 5, 6, 7}; // the WD19TB's monitor was seen on 2
    for (int pass = 0; pass < 2; pass++)
        for (int i = 0, p; i < 8 && (p = order[i], 1); i++) if (getOn(d, p, vcp, cur, max)) { gPort = p; return true; }
    gPort = -1;
    return false;
}

bool dock_present(void) { DP d = openHub(); if (d) CFRelease(d); return d != NULL; }

bool dock_get(uint8_t vcp, int *cur, int *max) {
    DP d = openHub(); if (!d) return false;
    bool ok = getRetry(d, vcp, cur, max);
    CFRelease(d); return ok;
}

static bool sendOn(DP d, uint8_t vcp, int v) {
    uint8_t h = v >> 8 & 0xff, l = v & 0xff, r[1];
    uint8_t q[7] = {0x51, 0x84, 0x03, vcp, h, l, (uint8_t)(0x6e ^ 0x51 ^ 0x84 ^ 0x03 ^ vcp ^ h ^ l)};
    return transact(d, gPort, q, 7, r, 1);
}

bool dock_send(uint8_t vcp, int v) {
    DP d = openHub(); if (!d) return false;
    int c, m; bool ok = (gPort >= 0 || getRetry(d, vcp, &c, &m)) && sendOn(d, vcp, v);
    CFRelease(d); return ok;
}

bool dock_set(uint8_t vcp, int v) {
    int c, m;
    for (int i = 0; i < 3; i++) {
        dock_send(vcp, v);
        usleep(50000);
        if (dock_get(vcp, &c, &m) && c == v) return true;
    }
    return false;
}
