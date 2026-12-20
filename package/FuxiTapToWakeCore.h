// SPDX-License-Identifier: BSD-2-Clause-Patent
// Pure C Tap-to-Wake state machine shared by FuxiTouchProbe.cpp and host ASan/UBSan tests.
// Suppresses raw digitizer reports while the display is asleep and emits a single debounced
// wake pulse on a clean single-finger tap after the post-sleep grace period.
#ifndef FUXI_TAP_TO_WAKE_CORE_H
#define FUXI_TAP_TO_WAKE_CORE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define FUXI_TTW_GRACE_NS     600000000ULL   // 600 ms post-sleep grace (ignore lift/brush at lock)
#define FUXI_TTW_DEBOUNCE_NS  1200000000ULL  // 1200 ms cooldown (double-tap cannot re-lock screen)

typedef struct {
    uint8_t enabled;
    uint8_t asleep;
    uint8_t had_contacts_at_sleep;
    uint64_t sleep_entered_ns;
    uint64_t last_wake_ns;
    uint32_t wake_pulses;
    uint32_t suppressed_reports;
} fuxi_ttw_state_t;

typedef enum {
    FUXI_TTW_PASS_THROUGH = 0,  // Display awake: forward normal multitouch HID report
    FUXI_TTW_SUPPRESS = 1,      // Display asleep: drop digitizer report, do not wake
    FUXI_TTW_WAKE = 2,          // Display asleep: drop digitizer report AND emit wake pulse
} fuxi_ttw_action_t;

static inline void fuxi_ttw_init(fuxi_ttw_state_t *st, uint8_t enabled) {
    if (!st) return;
    st->enabled = enabled ? 1u : 0u;
    st->asleep = 0u;
    st->had_contacts_at_sleep = 0u;
    st->sleep_entered_ns = 0u;
    st->last_wake_ns = 0u;
    st->wake_pulses = 0u;
    st->suppressed_reports = 0u;
}

static inline void fuxi_ttw_on_display_power(fuxi_ttw_state_t *st, uint8_t on, uint64_t now_ns, uint32_t current_contacts) {
    if (!st) return;
    if (on) {
        st->asleep = 0u;
        st->had_contacts_at_sleep = 0u;
    } else {
        if (!st->asleep) {
            st->asleep = 1u;
            st->sleep_entered_ns = now_ns;
            st->had_contacts_at_sleep = current_contacts ? 1u : 0u;
        }
    }
}

static inline fuxi_ttw_action_t fuxi_ttw_on_touch(fuxi_ttw_state_t *st,
                                                  uint32_t prev_contacts,
                                                  uint32_t new_contacts,
                                                  uint64_t now_ns) {
    if (!st || !st->asleep) return FUXI_TTW_PASS_THROUGH;
    st->suppressed_reports++;
    if (new_contacts == 0u) {
        st->had_contacts_at_sleep = 0u;
        return FUXI_TTW_SUPPRESS;
    }
    if (!st->enabled) return FUXI_TTW_SUPPRESS;
    // Wait until any finger held during lock has lifted before arming tap-to-wake.
    if (st->had_contacts_at_sleep) return FUXI_TTW_SUPPRESS;
    // Trigger strictly on clean single-finger rising edge (0 -> 1).
    if (prev_contacts != 0u || new_contacts != 1u) return FUXI_TTW_SUPPRESS;
    if (now_ns < st->sleep_entered_ns || (now_ns - st->sleep_entered_ns) < FUXI_TTW_GRACE_NS) {
        return FUXI_TTW_SUPPRESS;
    }
    if (st->last_wake_ns != 0u && now_ns >= st->last_wake_ns &&
        (now_ns - st->last_wake_ns) < FUXI_TTW_DEBOUNCE_NS) {
        return FUXI_TTW_SUPPRESS;
    }
    st->last_wake_ns = now_ns;
    st->wake_pulses++;
    return FUXI_TTW_WAKE;
}

#ifdef __cplusplus
}
#endif

#endif  // FUXI_TAP_TO_WAKE_CORE_H
