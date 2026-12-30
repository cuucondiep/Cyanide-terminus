#!/usr/bin/env python3
"""iOS 27: kernel access must be closed before iOS can end Cyanide.

Ending the process with the socket carrier open panics in sbflush
(uipc_socket2.c): panic-full-2026-12-28-183155, -183656 and -192151.

Backgrounding and screen lock are suspend boundaries: live tweak loops must
stop, the Duo SpringBoard session must be closed (keeping one-shot static
tweaks), and only then may kernel_session_shutdown() restore the carrier.
"""
from pathlib import Path
src = (Path(__file__).resolve().parents[2] / "Cyanide/SettingsViewController.m").read_text(encoding="utf-8")


def body(sig):
    at = src.index(sig + "\n{")
    return src[at:src.index("\n}\n", at)]


carrier = body("static BOOL settings_terminus_close_carrier_with_action_slot(const char *reason)")
assert "if (!terminus_backend_is_active() || terminus_backend_is_helper_client()) return YES;" in carrier
order = [
    "settings_request_all_live_loops_stop",
    "settings_wait_live_loops_stopped_for_switch",
    "remote_call_detach_gate_acquire",
    "settings_destroy_springboard_remote_call_locked_internal_ex(why, NO, YES)",
    "kernel_session_shutdown()",
]
for token in order:
    assert token in carrier, token
for earlier, later in zip(order, order[1:]):
    assert carrier.index(earlier) < carrier.index(later), (earlier, later)
for reset in (
    "g_kexploit_done = NO;",
    "g_springboard_rc_ready = 0;",
    "g_springboard_sandbox_escaped = 0;",
    "kutils_reset_self_cache();",
    "settings_notify_remote_call_state_changed_preserving_applied(YES);",
):
    assert carrier.index("kernel_session_shutdown()") < carrier.index(reset), reset
assert carrier.index("excport_teardown_bypass_begin") < carrier.index("pm_teardown_fastkill_session_for_terminate")
assert carrier.index("pm_teardown_fastkill_session_for_terminate") < carrier.index("kernel_session_shutdown()")
assert carrier.index("kernel_session_shutdown()") < carrier.index("excport_teardown_bypass_end")
assert carrier.index("settings_destroy_springboard_remote_call_locked_internal_ex(why, NO, YES)") < carrier.index("settings_forget_springboard_tweak_state_locked();") < carrier.index("kernel_session_shutdown()")
assert "@synchronized (settings_rc_lock())" in carrier
assert "remote_call_detach_gate_release" in carrier

idle = body("static BOOL settings_terminus_close_if_idle(void)")
assert idle.index("settings_try_claim_action_slot()") < idle.index("settings_terminus_close_carrier_with_action_slot") < idle.index("settings_release_actions_lock()")
assert "settings_terminus_suspend_close_needed()" in idle
assert "settings_cleanup_in_progress()" in idle
assert "ds_keepalive_release_idle();" in idle

needed = body("static BOOL settings_terminus_suspend_close_needed(void)")
assert "g_terminus_close_requested" in needed
assert "g_app_in_background" in needed
assert "!settings_screen_awake_cached()" in needed

close = body("static void settings_terminus_close_for_background(void)")
assert "expirationHandler" in close
assert close.count("settings_terminus_close_if_idle()") >= 3
assert "usleep(500000)" in close
assert "endTask" in close
assert "__sync_lock_test_and_set(&g_terminus_close_worker_active, 1)" in close
assert "g_terminus_close_requested = 1;" in close
assert close.count("settings_terminus_suspend_close_needed()") >= 3

enter = body("void settings_application_did_enter_background(void)")
assert "settings_detach_krw_for_background();" in enter
assert "settings_arm_terminus_live_duo_session();" not in enter
assert "if (terminusLocal || settings_krw_idle_detach_allowed())" in enter
term_guard = enter.index("if (terminusLocal) {")
term_return = enter.index("return;", term_guard)
assert enter.index("settings_detach_krw_for_background();") < term_return
# The old live-loop / Keep Alive block must sit after the Terminus return.
assert enter.index("settings_background_live_arm") > term_return
assert enter.index("settings_begin_statbar_background_task_async") > term_return

detach = body("void settings_detach_krw_for_background(void)")
assert "terminus_backend_is_active() && !terminus_backend_is_helper_client()" in detach
assert "settings_terminus_close_for_background();" in detach
assert detach.index("settings_terminus_close_for_background();") < detach.index("settings_install_terminus_helper_for_background();")
# The Terminus branch hands fastkill teardown to the close worker (under the
# background-task assertion and action slot) instead of duplicating it here.
term_branch = detach[detach.index("if (terminus_backend_is_active() && !terminus_backend_is_helper_client()) {"):
                     detach.index("settings_terminus_close_for_background();")]
assert "pm_teardown_fastkill_session_for_terminate" not in term_branch
assert "excport_teardown_bypass_begin" not in term_branch

transition = body("static void settings_krw_follow_screen_transition(void)")
assert "terminus_backend_is_active() && !terminus_backend_is_helper_client()" in transition
assert transition.index("terminus_backend_is_active() && !terminus_backend_is_helper_client()") < transition.index("settings_krw_idle_detach_allowed()")
assert transition.index("settings_detach_krw_for_background();") < transition.index("settings_krw_idle_detach_allowed()")
# A wake on the lock screen must not cancel a pending close; only returning
# to the app (foreground callbacks) clears the request.
assert "g_terminus_close_requested = 0;" not in transition
foreground = body("void settings_application_will_enter_foreground(void)")
assert "g_terminus_close_requested = 0;" in foreground
active = body("void settings_application_did_become_active(void)")
assert "g_terminus_close_requested = 0;" in active

run = body("static void settings_run_actions_internal(BOOL pendingOnly, NSSet<NSString *> *requestedKeys, BOOL freshRequest)")
tail = run[run.index("@finally {"):]
assert "else if (g_app_in_background)" in tail
assert "settings_terminus_close_for_background();" in tail
assert tail.index("terminus_backend_is_active() && !terminus_backend_is_helper_client()") < tail.index("settings_arm_terminus_live_duo_session();")
suspend = tail.index("const BOOL suspendClose = settings_terminus_suspend_close_needed();")
assert tail.index("if (suspendClose && terminusLocal)") > suspend
assert tail.index("!suspendClose &&") > suspend            # no auto-retry while suspending
assert tail.index("!suspendClose &&") < tail.index("settings_run_actions_internal(pendingOnly, onlyKeys, NO);")
follow_up = tail.index("if (__sync_bool_compare_and_swap(&g_settings_actions_rerun_requested, 1, 0))")
assert tail.index("if (suspendClose) {", follow_up) < tail.index("settings_run_actions_internal(nextPendingOnly, nextKeys, YES);")

term = body("void settings_best_effort_termination_cleanup(const char *reason)")
skipped = term[term.index("if (!locked)"):]
assert skipped.index("kernel_session_shutdown()") < skipped.index("return;")
prep = body("static BOOL settings_prepare_for_restart_sync(BOOL reboot)")
assert "(reboot || !terminus) && settings_ensure_kexploit_for_read()" in prep   # no session just to respring
assert prep.index("} else if (!terminus) {") < prep.index("respring_schedule_in_session(")
assert "g_kexploit_done || terminus_backend_is_active()" in prep
print("terminus exit ok")
